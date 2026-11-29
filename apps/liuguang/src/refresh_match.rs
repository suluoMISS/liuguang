//! 按内容帧率匹配输出刷新率（可选）。
//!
//! 背景：在“每个 vblank 都合成一次”的合成器上（例如 Denial），一张 30 fps 的
//! 动态壁纸在 165 Hz 面板上会被交替保持 5 / 6 个刷新周期（33.4 ms 与 36.4 ms
//! 交替），慢摇镜头因此出现节拍抖动；把输出切到 60 Hz 后同样的内容恰好是 2 个
//! 刷新周期，完全均匀。本模块负责在两档之间做选择，并通过合成器公开的控制
//! 协议（`outputs.get` / `outputs.apply`）下发。
//!
//! 只在合成器提供 Denial 控制 socket 时生效，其它合成器上所有函数都是空操作，
//! 因此不会影响既有行为。

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::Duration;

/// 单个输出模式。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Mode {
    pub width: u32,
    pub height: u32,
    pub refresh_millihz: u32,
}

impl Mode {
    fn refresh_hz(self) -> f64 {
        f64::from(self.refresh_millihz) / 1000.0
    }
}

/// 控制 socket 路径：`$XDG_RUNTIME_DIR/denial/control.sock`。
pub fn socket_path() -> Option<PathBuf> {
    let runtime = std::env::var_os("XDG_RUNTIME_DIR")?;
    let path = PathBuf::from(runtime).join("denial").join("control.sock");
    path.exists().then_some(path)
}

/// 内容帧率与某个刷新率之间的“不均匀度”：0 表示整数倍（每帧保持整数个刷新周期），
/// 数值越大越不均匀。`None` 表示帧率非法。
pub fn mismatch(refresh_hz: f64, content_fps: f64) -> Option<f64> {
    if !refresh_hz.is_finite()
        || !content_fps.is_finite()
        || refresh_hz <= 0.0
        || content_fps <= 0.0
    {
        return None;
    }
    let ratio = refresh_hz / content_fps;
    let rounded = ratio.round().max(1.0);
    Some((ratio - rounded).abs())
}

/// 在候选模式里选出与该内容帧率最匹配的一档。
///
/// 规则：优先整数倍（`mismatch <= tolerance`），同样的整数倍下取刷新率较低的一档
/// （更省电）；没有整数倍时取“最接近整数倍”的一档。`current` 已经足够匹配时
/// 直接返回它，避免无谓的切换。
pub fn best_refresh(content_fps: f64, modes: &[Mode], current: Option<Mode>) -> Option<u32> {
    if modes.is_empty() {
        return None;
    }
    let tolerance = 0.02;
    let score = |mode: Mode| mismatch(mode.refresh_hz(), content_fps).unwrap_or(f64::INFINITY);
    if let Some(current) = current {
        if score(current) <= tolerance {
            return Some(current.refresh_millihz);
        }
    }
    let mut integral: Vec<Mode> = modes
        .iter()
        .copied()
        .filter(|m| score(*m) <= tolerance)
        .collect();
    integral.sort_by_key(|m| m.refresh_millihz);
    if let Some(best) = integral.first() {
        return Some(best.refresh_millihz);
    }
    // 没有整数倍：选择偏差最小的一档；同分时偏向刷新率更高的那一档（保持桌面流畅）。
    let mut ranked: Vec<(f64, Mode)> = modes.iter().copied().map(|m| (score(m), m)).collect();
    ranked.sort_by(|a, b| {
        a.0.partial_cmp(&b.0)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| b.1.refresh_millihz.cmp(&a.1.refresh_millihz))
    });
    ranked.first().map(|(_, mode)| mode.refresh_millihz)
}

/// 从 `outputs.get` 结果里取某个输出的可用模式与当前模式。
fn parse_output(snapshot: &serde_json::Value, output: &str) -> Option<(Vec<Mode>, Option<Mode>)> {
    let outputs = snapshot.get("outputs")?.as_array()?;
    for entry in outputs {
        if entry.get("name").and_then(serde_json::Value::as_str) != Some(output) {
            continue;
        }
        let parse = |value: &serde_json::Value| -> Option<Mode> {
            Some(Mode {
                width: u32::try_from(value.get("width")?.as_u64()?).ok()?,
                height: u32::try_from(value.get("height")?.as_u64()?).ok()?,
                refresh_millihz: u32::try_from(value.get("refresh_millihz")?.as_u64()?).ok()?,
            })
        };
        let current = entry.get("current_mode").and_then(&parse);
        let modes = entry
            .get("modes")
            .and_then(serde_json::Value::as_array)
            .map(|list| list.iter().filter_map(&parse).collect())
            .unwrap_or_default();
        return Some((modes, current));
    }
    None
}

fn call(method: &str, params: Option<serde_json::Value>) -> Result<serde_json::Value, String> {
    let path = socket_path().ok_or_else(|| "合成器没有 Denial 控制 socket".to_owned())?;
    let mut stream = UnixStream::connect(&path)
        .map_err(|error| format!("连接 {} 失败：{error}", path.display()))?;
    let _ = stream.set_read_timeout(Some(Duration::from_millis(2000)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(2000)));
    let mut request = serde_json::json!({"version": 1, "id": 1, "method": method});
    if let Some(params) = params {
        request["params"] = params;
    }
    let line = serde_json::to_vec(&request).map_err(|error| format!("序列化请求失败：{error}"))?;
    stream
        .write_all(&line)
        .and_then(|()| stream.write_all(b"\n"))
        .map_err(|error| format!("写入合成器控制 socket 失败：{error}"))?;
    let mut buffer = Vec::new();
    let mut chunk = [0_u8; 16 * 1024];
    loop {
        let read = stream
            .read(&mut chunk)
            .map_err(|error| format!("读取合成器响应失败：{error}"))?;
        if read == 0 {
            break;
        }
        buffer.extend_from_slice(&chunk[..read]);
        if buffer.contains(&b'\n') {
            break;
        }
    }
    let text = String::from_utf8_lossy(&buffer);
    let first = text
        .lines()
        .next()
        .ok_or_else(|| "合成器没有返回响应".to_owned())?;
    let response: serde_json::Value =
        serde_json::from_str(first).map_err(|error| format!("解析合成器响应失败：{error}"))?;
    if response.get("ok").and_then(serde_json::Value::as_bool) != Some(true) {
        let message = response
            .get("error")
            .and_then(|error| error.get("message"))
            .and_then(serde_json::Value::as_str)
            .unwrap_or("未知错误");
        return Err(format!("合成器拒绝 {method}：{message}"));
    }
    Ok(response
        .get("result")
        .cloned()
        .unwrap_or(serde_json::Value::Null))
}

/// 查询某个输出当前可用的刷新率列表与当前模式。
pub fn query_modes(output: &str) -> Result<(Vec<Mode>, Option<Mode>), String> {
    let snapshot = call("outputs.get", None)?;
    parse_output(&snapshot, output).ok_or_else(|| format!("合成器里没有输出 {output}"))
}

/// 按内容帧率把输出切到最匹配的刷新率。
///
/// 返回实际生效的刷新率（毫赫兹）；已经在目标模式上时返回 `Ok(None)`。
pub fn match_content_fps(output: &str, content_fps: f64) -> Result<Option<u32>, String> {
    if !content_fps.is_finite() || content_fps <= 0.0 {
        return Ok(None);
    }
    let (modes, current) = query_modes(output)?;
    let Some(target) = best_refresh(content_fps, &modes, current) else {
        return Ok(None);
    };
    let current_refresh = current.map(|mode| mode.refresh_millihz);
    if current_refresh == Some(target) {
        return Ok(None);
    }
    apply_refresh(output, target)?;
    Ok(Some(target))
}

/// 通过 `outputs.apply` + `outputs.confirm` 切换某个输出的刷新率。
///
/// 只改目标输出的 `refresh_millihz`，其余输出的位置/缩放/变换原样回传；`persistent`
/// 为 false，不写用户配置，重启合成器后恢复原样。
pub fn apply_refresh(output: &str, refresh_millihz: u32) -> Result<(), String> {
    let snapshot = call("outputs.get", None)?;
    let serial = snapshot
        .get("serial")
        .and_then(serde_json::Value::as_u64)
        .ok_or_else(|| "合成器没有返回配置序号".to_owned())?;
    let outputs = snapshot
        .get("outputs")
        .and_then(serde_json::Value::as_array)
        .ok_or_else(|| "合成器没有返回输出列表".to_owned())?;
    let mut request_outputs = Vec::with_capacity(outputs.len());
    let mut applied = false;
    for entry in outputs {
        let name = entry
            .get("name")
            .and_then(serde_json::Value::as_str)
            .ok_or_else(|| "输出缺少名称".to_owned())?;
        let mut mode = entry
            .get("current_mode")
            .cloned()
            .ok_or_else(|| format!("输出 {name} 没有当前模式"))?;
        if name == output {
            let width = mode.get("width").cloned().unwrap_or_default();
            let height = mode.get("height").cloned().unwrap_or_default();
            mode = serde_json::json!({
                "width": width,
                "height": height,
                "refresh_millihz": refresh_millihz,
            });
            applied = true;
        }
        request_outputs.push(serde_json::json!({
            "name": name,
            "enabled": entry.get("enabled").cloned().unwrap_or_default(),
            "powered": entry.get("powered").cloned().unwrap_or_default(),
            "x": entry.get("x").cloned().unwrap_or_default(),
            "y": entry.get("y").cloned().unwrap_or_default(),
            "scale": entry.get("scale").cloned().unwrap_or_default(),
            "transform": entry.get("transform").cloned().unwrap_or_default(),
            "adaptive_sync": entry.get("adaptive_sync").cloned().unwrap_or_default(),
            "mode": mode,
        }));
    }
    if !applied {
        return Err(format!("合成器里没有输出 {output}"));
    }
    let params = serde_json::json!({
        "serial": serial,
        "persistent": false,
        "confirmation_timeout_milliseconds": 10000_u32,
        "outputs": request_outputs,
    });
    let result = call("outputs.apply", Some(params))?;
    if let Some(token) = result
        .get("pending_confirmation")
        .and_then(|pending| pending.get("token"))
        .cloned()
    {
        call("outputs.confirm", Some(serde_json::json!({"token": token})))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mode(width: u32, height: u32, refresh_millihz: u32) -> Mode {
        Mode {
            width,
            height,
            refresh_millihz,
        }
    }

    #[test]
    fn mismatch_is_zero_only_for_integral_ratios() {
        assert_eq!(mismatch(60.0, 30.0), Some(0.0));
        assert!(mismatch(165.002, 30.0).is_some_and(|value| (value - 0.5).abs() < 1e-3));
        assert!(mismatch(165.002, 60.0).is_some_and(|value| (value - 0.25).abs() < 1e-3));
        assert_eq!(mismatch(0.0, 30.0), None);
        assert_eq!(mismatch(165.0, 0.0), None);
    }

    #[test]
    fn thirty_fps_prefers_sixty_over_one_sixty_five() {
        let modes = [mode(2560, 1600, 60_002), mode(2560, 1600, 165_002)];
        assert_eq!(best_refresh(30.0, &modes, None), Some(60_002));
        assert_eq!(best_refresh(60.0, &modes, None), Some(60_002));
    }

    #[test]
    fn one_hundred_twenty_fps_prefers_the_highest_mode() {
        let modes = [mode(2560, 1600, 60_002), mode(2560, 1600, 165_002)];
        assert_eq!(best_refresh(120.0, &modes, None), Some(165_002));
    }

    #[test]
    fn current_mode_is_kept_when_it_already_matches() {
        let modes = [mode(2560, 1600, 60_002), mode(2560, 1600, 165_002)];
        assert_eq!(
            best_refresh(30.0, &modes, Some(mode(2560, 1600, 60_002))),
            Some(60_002)
        );
    }

    #[test]
    fn twenty_four_fps_picks_the_closest_mode_when_no_integral_ratio_exists() {
        let modes = [mode(2560, 1600, 60_002), mode(2560, 1600, 165_002)];
        // 60/24 = 2.5（偏差 0.5）；165/24 = 6.875（偏差 0.125）。
        assert_eq!(best_refresh(24.0, &modes, None), Some(165_002));
    }
}
