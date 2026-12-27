-- xagent/core/loop.lua — the agentic loop (coroutine form).
--
-- One call to run() drives a full user turn to completion: stream the model,
-- collect the assistant message, and while stop_reason == 'tool_use' run the
-- tools and feed results back. MUST run inside a coroutine (it awaits the
-- streaming client and, via tools, the subprocess RPC).

local async = dofile('scripts/core/share/xasync.lua')
local provider = require('xagent.llm.provider')
local tools_run = require('xagent.core.tools_run')
local compaction = require('xagent.context.compaction')
local tokens = require('xagent.context.tokens')

local M = {}

M.MAX_TURNS = 500
local DEFAULT_MAX_TOKENS = 4096

-- Upper bound for the max_tokens auto-escalation (see the streaming loop in
-- M.run). max_tokens is a ceiling billed on ACTUAL output, not a reservation, so
-- raising it costs nothing until the model actually produces more — but it MUST
-- stay at or below the model's hard output limit or the API rejects the request.
-- 32000 is safe for current Opus/Sonnet; override per-call via opts.max_tokens_ceiling.
M.MAX_TOKENS_CEILING = 32000

function M.next_output_limit(limit, ceiling)
    return math.min(limit * 2, ceiling or M.MAX_TOKENS_CEILING)
end

-- One streaming turn. Streams text out via on_text; returns (result, err).
local function stream_turn(cfg, params, on_text, on_tool_use_start, on_stream_retry, on_stream_resumed)
    return async.await(function(resolve)
        provider.stream_message(cfg, params, {
            on_text = on_text,
            on_stream_retry = on_stream_retry,
            on_stream_resumed = on_stream_resumed,
            on_tool_use_start = on_tool_use_start,
            on_done = function(result) resolve(result, nil) end,
            on_error = function(err) resolve(nil, err) end,
        })
    end)
end

-- opts:
--   cfg          LLM config (api_key, base_url, model, ...)
--   messages     message array (mutated in place as the turn progresses)
--   system       system prompt string
--   tools        Anthropic tools param (from registry.to_api_params())
--   ctx          tool context ({ cwd, ... })
--   max_tokens   per-call cap (default 4096)
--   on_event     fn(event) — text|tool_use|tool_result|assistant|usage|done|error
-- Returns: { stop_reason, usage, turns }
-- Before a turn, fold the history down if it's near the context window. Anchors
-- the estimate on the last real usage we saw. Replaces `messages` in place (so
-- a session holding the same table reference sees the compacted history) and
-- emits a 'compact' event when anything changed.
local function maybe_compact(opts, messages, emit, last_usage, anchor)
    local res = compaction.auto_compact_if_needed({
        session_id = opts.session and opts.session.id,
        should_stop = opts.should_stop,
        messages = messages, cfg = opts.cfg, system = opts.system, tools = opts.tools,
        usage = last_usage, usage_anchor_index = anchor,
        notify = function() emit({ type = 'compact_start' }) end,
    })
    if res.did_compact or res.did_micro then
        compaction.replace_in_place(messages, res.messages)
    end
    if res.error == 'cancelled' then return false, true end
    if res.did_compact or res.did_micro or res.error then
        emit({ type = 'compact', did_compact = res.did_compact, did_micro = res.did_micro,
               summary = res.summary, kept_tail = res.kept_tail, estimated = res.estimated, error = res.error })
        if res.did_compact then return true end   -- history reshaped: anchor is now stale
    end
    return false
end

-- Emit the current context-budget snapshot (drives the GUI meter).
local function emit_budget(opts, messages, emit, last_usage, anchor)
    local snap = tokens.build_budget_snapshot(messages, {
        model = opts.cfg and opts.cfg.model,
        context_window = opts.cfg and opts.cfg.context_window,
        usage = last_usage, usage_anchor_index = anchor, system = opts.system,
    })
    emit({ type = 'budget', budget = snap })
end

local turn_log = require('xagent.core.turn_log')

function M.run(opts)
    local images = require('xagent.llm.image_files')
    local session = opts.session or {}
    local messages = opts.messages
    local function append(message)
        messages[#messages + 1] = message
        if opts.full_history then opts.full_history[#opts.full_history + 1] = message end
    end
    local question, web_state = messages[#messages], nil
    local round = 0
    local function emit(ev)
        if ev.type == 'done' or ev.type == 'error' then
            turn_log.write(session, round, 'stop', ev.stop_reason or (ev.error and 'error' or 'missing'), ev.error)
        end
        if opts.on_event then opts.on_event(ev) end
    end

    -- Summed over every request this turn (input/output and the cache counters).
    local total = { input_tokens = 0, output_tokens = 0 }
    tokens.add_usage(total, opts.routing_usage)
    -- Anchor the token estimate on the model's real usage: after each turn the
    -- newest response gives an exact count up to the assistant message; the only
    -- tokens we estimate are tool_result turns appended afterward.
    local last_usage, anchor = opts.last_usage, opts.usage_anchor_index

    for turn = 1, (opts.max_turns or M.MAX_TURNS) do
        round = turn
        -- Cancellation point: checked at the turn boundary, where the history is
        -- in a clean state (any tool_use already has its paired tool_result), so
        -- a cancelled session can be saved and resumed without a dangling pair.
        local cancelled = opts.should_stop and opts.should_stop()
        if not cancelled then
            local compacted
            compacted, cancelled = maybe_compact(opts, messages, emit, last_usage, anchor)
            if compacted then last_usage, anchor = nil, nil end
        end
        -- Compaction can yield for a full model round-trip.
        if cancelled then
            emit({ type = 'done', stop_reason = 'cancelled', usage = total })
            return { stop_reason = 'cancelled',
                     usage = total,
                     last_usage = last_usage, usage_anchor_index = anchor, turns = turn }
        end

        -- Stream the turn, escalating max_tokens if the model gets cut off
        -- mid-output (stop_reason == 'max_tokens'). A tool_use whose JSON argument
        -- is truncated can't be parsed (→ a broken _raw input); a truncated text
        -- answer is just incomplete. Either way we DISCARD the truncated attempt
        -- and re-stream with a doubled cap, up to the model's output ceiling. The
        -- cost is only the (rare) wasted attempt, since max_tokens bills on actual
        -- output. The 'truncated_retry' event lets the UI drop the partial output
        -- so the re-stream doesn't duplicate it.
        local eff_max = opts.max_tokens or DEFAULT_MAX_TOKENS
        local ceiling = math.max(eff_max, opts.max_tokens_ceiling or M.MAX_TOKENS_CEILING)
        local result, err, retries
        local outgoing = session.vision_disabled and images.text_only(messages) or messages
        while true do
            local streamed = false
            retries = 0
            turn_log.write(session, turn, 'request')
            result, err = stream_turn(
                opts.cfg,
                {
                    session_id = session.id,
                    messages = outgoing,
                    continue_response = not opts.full_history and outgoing == messages,
                    should_stop = opts.should_stop,
                    system = opts.system,
                    tools = opts.tools,
                    max_tokens = eff_max,
                },
                function(delta) streamed = true; emit({ type = 'text', text = delta }) end,
                function(id, name) streamed = true; emit({ type = 'tool_use_start', id = id, name = name }) end,
                function(attempt, partial, failure)
                    retries = attempt
                    turn_log.write(session, turn, partial and 'partial_retry' or 'retry', attempt, failure)
                    streamed = false
                    emit({ type = 'stream_retry', attempt = attempt })
                end,
                function() emit({ type = 'stream_resumed' }) end
            )
            turn_log.write(session, turn, 'response', result and result.stop_reason, err)
            if err and not streamed and not session.vision_disabled and images.vision_rejected(err)
                and not (opts.should_stop and opts.should_stop()) then
                outgoing = images.text_only(messages)
                if outgoing == messages then break end
                session.vision_disabled = true
                emit({type = 'vision_rejected'})
            elseif err or result.stop_reason ~= 'max_tokens' or eff_max >= ceiling then
                break
            else
                -- The discarded attempt was still billed.
                tokens.add_usage(total, result.usage)
                local new_max = M.next_output_limit(eff_max, ceiling)
                emit({ type = 'truncated_retry', from = eff_max, to = new_max, turn = turn })
                eff_max = new_max
            end
        end

        if err then
            if opts.should_stop and opts.should_stop() then
                emit({ type = 'done', stop_reason = 'cancelled', usage = total })
                return { stop_reason = 'cancelled', usage = total, turns = turn,
                         last_usage = last_usage, usage_anchor_index = anchor }
            end
            emit({ type = 'error', error = err, retries = retries })
            return { stop_reason = 'error', usage = total, turns = turn }
        end

        local assistant = result.message
        append(assistant)
        tokens.add_usage(total, result.usage)
        emit({ type = 'assistant', message = assistant, usage = result.usage })

        -- The response's usage covers system + every message up to (and
        -- including) this assistant turn; anchor future estimates on it. When
        -- the server sent no usage (usage_missing), its zeros would anchor the
        -- budget at 0 and stall auto-compaction, so keep the previous anchor
        -- and let everything after it be estimated.
        if not result.usage_missing then
            last_usage, anchor = result.usage, #messages
        end
        emit_budget(opts, messages, emit, last_usage, anchor)

        if result.stop_reason ~= 'tool_use' then
            emit({ type = 'done', stop_reason = result.stop_reason,
                   usage = total,
                   last_usage = last_usage, usage_anchor_index = anchor })
            return { stop_reason = result.stop_reason,
                     usage = total,
                     last_usage = last_usage, usage_anchor_index = anchor, turns = turn }
        end

        -- Run the requested tools and append their results as a user turn.
        local web_batch = false
        for _, block in ipairs(assistant.content) do
            if block.type == 'tool_use' and (block.name == 'WebSearch' or block.name == 'WebFetch') then
                web_state = web_state or require('xagent.tools.web_research').new(question)
                web_batch = true
                break
            end
        end
        local tool_results = tools_run.run(assistant.content, opts.ctx, opts.on_event, opts.should_stop, web_state, session.vision_disabled)
        if web_batch then
            require('xagent.tools.web_content').checkpoint(web_state, assistant.content, tool_results)
        end
        append({ role = 'user', content = tool_results })
        turn_log.write(session, turn, 'tools_done')
    end

    emit({ type = 'done', stop_reason = 'max_turns', usage = total })
    return { stop_reason = 'max_turns',
             usage = total,
             last_usage = last_usage, usage_anchor_index = anchor, turns = opts.max_turns or M.MAX_TURNS }
end

return M
