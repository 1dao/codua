local api_log = require('xagent.llm.api_log')
local tokens = require('xagent.context.tokens')
local proxy = dofile('scripts/core/share/xproxy.lua')

local M = {}

local function status(record)
    if not record.done then return '进行中' end
    if record.error then return '失败' end
    return '完成'
end

local function catalog(session_id)
    local records = api_log.list(session_id)
    local fields = {'ok', 'ready'}
    for i = #records, 1, -1 do
        local rec = records[i]
        local label = string.format('#%d  %s  %s', rec.seq, os.date('%H:%M:%S', rec.ts), status(rec))
        if not rec.done then fields[2] = 'pending' end
        if rec.status then label = label .. ' · ' .. rec.status end
        fields[#fields + 1] = tostring(rec.seq)
        fields[#fields + 1] = label
    end
    return fields
end

local function request_text(rec)
    local lines = {(rec.method or 'POST') .. ' ' .. (proxy.redact(rec.url) or '')}
    local keys = {}
    for key in pairs(rec.headers or {}) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do lines[#lines + 1] = key .. ': ' .. tostring(rec.headers[key]) end
    lines[#lines + 1] = ''
    lines[#lines + 1] = rec.request or ''
    if rec.req_truncated then
        lines[#lines + 1] = string.format('\n…[请求体已截断，原始 %d 字节]', rec.request_bytes or 0)
    end
    return table.concat(lines, '\n')
end

local function response_text(rec)
    if not rec.done then return '（进行中）' end
    local body = rec.raw_response
    if not body or body == '' then body = rec.error or rec.answer_full or '' end
    return body .. (rec.raw_truncated and '\n…[原始响应已截断]' or '')
end

local function preview(body)
    local limit = 7000
    if #body <= limit then return body end
    while body:byte(limit + 1) >= 0x80 and body:byte(limit + 1) <= 0xBF do limit = limit - 1 end
    return body:sub(1, limit) .. '\n…'
end

local function summary(rec)
    local lines = {
        string.format('#%d  %s', rec.seq, os.date('%Y-%m-%d %H:%M:%S', rec.ts)),
        '模型：' .. (rec.model or '?'),
        '状态：' .. status(rec) .. (rec.status and ' · HTTP ' .. rec.status or ''),
    }
    if rec.stop_reason then lines[#lines + 1] = '停止原因：' .. rec.stop_reason end
    if rec.elapsed_ms then lines[#lines + 1] = '耗时：' .. rec.elapsed_ms .. ' ms' end
    if rec.usage then
        local hit = tokens.cache_hit_ratio(rec.usage)
        lines[#lines + 1] = string.format('输入 %d · 输出 %d%s',
            tokens.total_input_tokens(rec.usage), rec.usage.output_tokens or 0,
            hit and string.format(' · 缓存命中 %.0f%%', hit * 100) or '')
    end
    if rec.error then lines[#lines + 1] = rec.error end
    return table.concat(lines, '\n')
end

function M.request(fields, session_id)
    local action, id = fields[1], tonumber(fields[2])
    if action == 'logs' then return catalog(session_id) end
    if action == 'log-clear' then api_log.clear(session_id); return catalog(session_id) end
    for _, rec in ipairs(api_log.list(session_id)) do
        if rec.seq == id then
            if action == 'log-read' then
                return {'ok', summary(rec), preview(request_text(rec)), preview(response_text(rec))}
            elseif action == 'log-request' then
                return {'ok', request_text(rec)}
            elseif action == 'log-response' then
                return {'ok', response_text(rec)}
            end
            break
        end
    end
    return {'error', '此请求记录已清除，请刷新列表。'}
end

return M
