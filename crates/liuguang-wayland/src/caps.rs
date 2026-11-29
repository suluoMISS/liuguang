//! 合成器能力探测：桌面壁纸层依赖的协议是否**真的**存在。
//!
//! 为什么要探测而不是猜桌面名字：`XDG_CURRENT_DESKTOP` 是会话级环境变量，
//! 可能过期、被子会话继承或用启动器硬编码（在 niri 里开出的终端也可能带着
//! `KDE`）。真正决定能不能铺壁纸的是合成器有没有广播 `zwlr_layer_shell_v1`
//! 这个全局对象。安装脚本据此给出准确结论，而不是"名字不在名单里就放行、
//! 名字在名单里就拒绝"。
//!
//! 这个探测只连接、枚举全局对象，不创建 surface，也不提交任何画面。

use wayland_client::protocol::wl_registry;
use wayland_client::{Connection, Dispatch, QueueHandle};

/// 壁纸层需要的协议。
pub const REQUIRED_INTERFACES: &[&str] = &["zwlr_layer_shell_v1"];

/// 一次探测的结果。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CompositorCaps {
    /// 合成器广播的全部全局接口名（去重后按字典序）。
    pub interfaces: Vec<String>,
    /// 壁纸层依赖的协议是否齐全。
    pub layer_shell: bool,
}

impl CompositorCaps {
    /// 缺失的必需接口（空 = 齐全）。
    #[must_use]
    pub fn missing(&self) -> Vec<&'static str> {
        REQUIRED_INTERFACES
            .iter()
            .copied()
            .filter(|name| !self.interfaces.iter().any(|it| it == name))
            .collect()
    }

    /// 供安装脚本读取的一行输出（key=value，稳定格式）。
    #[must_use]
    pub fn summary_line(&self) -> String {
        format!(
            "layer_shell={} missing={} interfaces={}",
            if self.layer_shell { "yes" } else { "no" },
            if self.missing().is_empty() {
                "-".to_string()
            } else {
                self.missing().join(",")
            },
            self.interfaces.len()
        )
    }
}

#[derive(Default)]
struct CapsState {
    interfaces: Vec<String>,
}

impl Dispatch<wl_registry::WlRegistry, ()> for CapsState {
    fn event(
        state: &mut Self,
        _registry: &wl_registry::WlRegistry,
        event: wl_registry::Event,
        _data: &(),
        _conn: &Connection,
        _qhandle: &QueueHandle<Self>,
    ) {
        if let wl_registry::Event::Global { interface, .. } = event {
            if !state.interfaces.iter().any(|it| it == &interface) {
                state.interfaces.push(interface);
            }
        }
    }
}

/// 连接当前会话的合成器，枚举它广播的全局对象。
///
/// 失败（没有 `WAYLAND_DISPLAY`、socket 不存在、协议错误）返回可读原因；
/// 调用方（CLI / 安装脚本）据此决定是"环境不对"还是"合成器不支持"。
pub fn probe_compositor() -> Result<CompositorCaps, String> {
    let conn = Connection::connect_to_env().map_err(|e| format!("连接合成器失败: {e}"))?;
    let mut queue = conn.new_event_queue::<CapsState>();
    let qh = queue.handle();
    let _registry = conn.display().get_registry(&qh, ());
    let mut state = CapsState::default();
    queue
        .roundtrip(&mut state)
        .map_err(|e| format!("枚举全局对象失败: {e}"))?;
    let _ = conn.flush();
    let mut interfaces = state.interfaces;
    interfaces.sort();
    interfaces.dedup();
    let layer_shell = REQUIRED_INTERFACES
        .iter()
        .all(|name| interfaces.iter().any(|it| it == name));
    Ok(CompositorCaps {
        interfaces,
        layer_shell,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn summary_reports_missing_protocol() {
        let caps = CompositorCaps {
            interfaces: vec!["wl_compositor".to_string(), "wl_shm".to_string()],
            layer_shell: false,
        };
        assert_eq!(
            caps.summary_line(),
            "layer_shell=no missing=zwlr_layer_shell_v1 interfaces=2"
        );
        assert_eq!(caps.missing(), vec!["zwlr_layer_shell_v1"]);
    }

    #[test]
    fn summary_reports_supported() {
        let caps = CompositorCaps {
            interfaces: vec![
                "wl_compositor".to_string(),
                "zwlr_layer_shell_v1".to_string(),
            ],
            layer_shell: true,
        };
        assert_eq!(
            caps.summary_line(),
            "layer_shell=yes missing=- interfaces=2"
        );
        assert!(caps.missing().is_empty());
    }
}
