//! MCP JSON-RPC 2.0 server over stdio and bearer-authenticated loopback HTTP (`127.0.0.1`).

#[cfg(unix)]
use std::path::PathBuf;

#[cfg(unix)]
use colleo_mcp::call_control_socket;
use colleo_mcp::{tools_manifest, verify_bearer};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpListener;

#[cfg(unix)]
fn control_sock() -> PathBuf {
    let port: u16 = std::env::var("COLLEO_PORT")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(8765);
    colleo_server::hub::control_socket_path(port)
        .unwrap_or_else(|_| PathBuf::from(format!(".colleo/control-{port}.sock")))
}

async fn handle_rpc(req: &Value) -> Option<Value> {
    let id = req.get("id")?.clone();
    let method = req.get("method").and_then(Value::as_str).unwrap_or("");
    let result = match method {
        "initialize" => Ok(json!({
            "protocolVersion": "2024-11-05",
            "serverInfo": { "name": "colleo", "version": env!("CARGO_PKG_VERSION") },
            "capabilities": { "tools": {} }
        })),
        "tools/list" => Ok(json!({ "tools": tools_manifest() })),
        "tools/call" => {
            let params = req.get("params").cloned().unwrap_or_else(|| json!({}));
            let tool = params.get("name").and_then(Value::as_str).unwrap_or("");
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            let op = match tool {
                "colleo_observe" => "observe",
                "colleo_run_task" => "run_task",
                "colleo_task_status" => "task_status",
                "colleo_tasks" => "tasks",
                "colleo_act" => "act",
                "colleo_decide" => "decide",
                "colleo_stop" => "stop",
                "colleo_set_mode" => "set_mode",
                _ => "",
            };
            if op.is_empty() {
                Err(format!("unknown tool: {tool}"))
            } else {
                let mut payload = args.as_object().cloned().unwrap_or_default();
                payload.insert("op".into(), json!(op));
                #[cfg(unix)]
                let res = call_control_socket(&control_sock(), &Value::Object(payload)).await;
                #[cfg(not(unix))]
                let res = Err::<Value, String>("unix control socket unavailable on this OS".into());
                res.map(|val| json!({ "content": [{ "type": "text", "text": val.to_string() }] }))
            }
        }
        _ => Err(format!("unsupported method: {method}")),
    };
    Some(match result {
        Ok(val) => json!({ "jsonrpc": "2.0", "id": id, "result": val }),
        Err(msg) => json!({ "jsonrpc": "2.0", "id": id, "error": { "code": -32000, "message": msg } }),
    })
}

pub async fn serve_stdio() -> Result<(), String> {
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    let mut stdout = tokio::io::stdout();
    while let Some(line) = lines.next_line().await.map_err(|e| e.to_string())? {
        if line.trim().is_empty() {
            continue;
        }
        let Ok(req) = serde_json::from_str::<Value>(&line) else {
            continue;
        };
        if let Some(resp) = handle_rpc(&req).await {
            stdout
                .write_all(format!("{resp}\n").as_bytes())
                .await
                .map_err(|e| e.to_string())?;
            stdout.flush().await.map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

pub async fn serve_http(addr: &str) -> Result<(), String> {
    let (host, port_s) = addr
        .rsplit_once(':')
        .ok_or_else(|| "MCP HTTP address must be 127.0.0.1:PORT".to_string())?;
    if host != "127.0.0.1" {
        return Err("MCP HTTP requires 127.0.0.1".into());
    }
    let token = std::env::var("COLLEO_MCP_TOKEN").unwrap_or_default();
    if token.len() < 32 || !token.is_ascii() || token.contains(' ') {
        return Err("Set COLLEO_MCP_TOKEN to a random token (32+ printable ASCII chars, no spaces)".into());
    }
    let port: u16 = port_s.parse().map_err(|_| "invalid port".to_string())?;
    let listener = TcpListener::bind((host, port)).await.map_err(|e| e.to_string())?;
    eprintln!("colleo mcp HTTP listening on http://{host}:{port}");
    loop {
        let Ok((mut stream, _)) = listener.accept().await else {
            continue;
        };
        let tok = token.clone();
        tokio::spawn(async move {
            let mut buf = vec![0u8; 64 * 1024];
            let Ok(n) = stream.read(&mut buf).await else {
                return;
            };
            if n == 0 {
                return;
            }
            let raw = String::from_utf8_lossy(&buf[..n]);
            let (head, body) = raw.split_once("\r\n\r\n").unwrap_or((&raw, ""));
            let auth = head.lines().find_map(|l| {
                let (k, v) = l.split_once(':')?;
                k.eq_ignore_ascii_case("authorization").then_some(v.trim())
            });
            if !verify_bearer(auth, &tok) {
                let _ = stream
                    .write_all(b"HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                    .await;
                return;
            }
            let reply = match serde_json::from_str::<Value>(body.trim()) {
                Ok(req) => handle_rpc(&req).await.unwrap_or_else(|| json!({})),
                Err(_) => {
                    json!({ "jsonrpc": "2.0", "id": null, "error": { "code": -32700, "message": "parse error" } })
                }
            };
            let out = reply.to_string();
            let http = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{out}",
                out.len()
            );
            let _ = stream.write_all(http.as_bytes()).await;
        });
    }
}
