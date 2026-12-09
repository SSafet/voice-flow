import json
import os
import sys

LOG = os.path.join(os.path.dirname(os.environ["CODEX_PATH"]), "fake-acp.jsonl")
sessions = 0
waiting = None


def log(message):
    with open(LOG, "a") as handle:
        handle.write(json.dumps(message) + "\n")


def send(message):
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def update(session, body):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": session, "update": body}})


def chunk(session, text, message_id=None):
    body = {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}}
    if message_id:
        body["messageId"] = message_id
    update(session, body)


def result(request_id, value):
    send({"jsonrpc": "2.0", "id": request_id, "result": value})


def error(request_id, message):
    send({"jsonrpc": "2.0", "id": request_id,
          "error": {"code": -32603, "message": "Internal error", "data": {"message": message}}})


def options():
    return {"configOptions": [
        {"id": "model", "currentValue": "gpt-default"},
        {"id": "reasoning_effort", "currentValue": "medium"},
        {"id": "mode", "currentValue": "agent"},
    ]}


def permission(request_id, session, tool_call, meta, choices):
    params = {"sessionId": session, "toolCall": tool_call,
              "options": [{"optionId": option_id, "name": option_id, "kind": kind} for option_id, kind in choices]}
    if meta:
        params["_meta"] = meta
    send({"jsonrpc": "2.0", "id": request_id, "method": "session/request_permission", "params": params})


def valid_system_prompt(params):
    prompt = params.get("systemPrompt")
    if prompt is None:
        return True
    content = prompt.get("content") if isinstance(prompt, dict) else None
    return (prompt.get("mode") == "append" and isinstance(content, list) and content
            and all(isinstance(block, dict) and block.get("type") == "text" for block in content))


for line in sys.stdin:
    message = json.loads(line)
    log(message)
    method = message.get("method")
    if method is None:
        if waiting and waiting["kind"] == "permission":
            waiting["answers"][message["id"]] = message["result"]["outcome"].get("optionId", "cancelled")
            if len(waiting["answers"]) == 2:
                answers = waiting["answers"]
                chunk(waiting["session"], f"mcp={answers[900]} shell={answers[901]}")
                result(waiting["id"], {"stopReason": "end_turn"})
                waiting = None
        continue
    request_id = message.get("id")
    params = message.get("params", {})
    if method == "initialize":
        http = not os.path.exists(os.path.join(os.path.dirname(os.environ["CODEX_PATH"]), "no-http"))
        result(request_id, {"protocolVersion": 1, "agentCapabilities": {"mcpCapabilities": {"http": http}}})
    elif method in ("session/new", "session/resume") and not valid_system_prompt(params):
        error(request_id, "systemPrompt requires append mode and text content")
    elif method == "session/new":
        sessions += 1
        result(request_id, {"sessionId": f"thr-{sessions}", **options()})
    elif method == "session/resume":
        if params["sessionId"].startswith("gone"):
            error(request_id, f"no rollout found for thread id {params['sessionId']}")
        else:
            result(request_id, options())
    elif method == "session/set_config_option":
        if params["value"] == "bad-model":
            error(request_id, "unknown model bad-model")
        else:
            result(request_id, options())
    elif method == "session/close":
        result(request_id, {})
    elif method == "session/cancel":
        if waiting and waiting["kind"] == "cancel" and waiting["session"] == params["sessionId"]:
            result(waiting["id"], {"stopReason": "cancelled"})
            waiting = None
    elif method == "session/prompt":
        session = params["sessionId"]
        text = params["prompt"][0]["text"]
        if "PERMISSION" in text:
            update(session, {"sessionUpdate": "tool_call", "toolCallId": "call-vf", "title": "voiceflow_overlay",
                             "kind": "other", "rawInput": {"server": "voiceflow", "tool": "voiceflow_overlay"}})
            waiting = {"kind": "permission", "id": request_id, "session": session, "answers": {}}
            permission(900, session, {"toolCallId": "call-vf"}, {"is_mcp_tool_approval": True},
                       [("allow_once", "allow_once"), ("allow_session", "allow_always"), ("cancel", "reject_once")])
            permission(901, session, {"toolCallId": "call-sh", "title": "Run curl", "rawInput": {"command": "curl x"}},
                       None, [("approved", "allow_once"), ("abort", "reject_once")])
        elif "WAIT" in text:
            chunk(session, "working")
            waiting = {"kind": "cancel", "id": request_id, "session": session}
        elif "CLIENT" in text:
            send({"jsonrpc": "2.0", "id": 77, "method": "fs/read_text_file", "params": {"sessionId": session}})
            chunk(session, "asked")
            result(request_id, {"stopReason": "end_turn"})
        else:
            images = [block["mimeType"] for block in params["prompt"][1:] if block.get("type") == "image"]
            update(session, {"sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "voiceflow_overlay",
                             "kind": "other", "rawInput": {"server": "voiceflow", "tool": "voiceflow_overlay"}})
            chunk(session, "Hel", "m1")
            chunk(session, "lo", "m1")
            chunk(session, "World " + ",".join(images), "m2")
            update(session, {"sessionUpdate": "usage_update", "used": 1200, "size": 128000})
            result(request_id, {"stopReason": "end_turn", "usage": {"totalTokens": 9}})
