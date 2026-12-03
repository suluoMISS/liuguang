//! 布局：四档自适应（`docs/TUI_DESIGN.md` §4）。
//!
//! 纯函数：给定面积返回各区域矩形。**所有计算都用饱和运算**，
//! 保证任何尺寸（含极小/零面积）都不会出现负宽度、越界或 panic。

use ratatui::layout::Rect;

/// 布局档位。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tier {
    /// 宽：`w>=120 && h>=28` —— 顶栏 2 行 + 三栏 + 底栏 2 行。
    Wide,
    /// 中：`80<=w<120` —— 顶部单行 Tab + 列表/详情两栏。
    Medium,
    /// 小：`w<80 || h<24` —— 单栏 + 左右键切子页。
    Small,
    /// 极小：`w<60 || h<18` —— 只显示"终端过小 + 当前状态 + 最小快捷键"。
    Tiny,
}

/// 判定档位（阈值与设计文档一致）。
pub fn tier(area: Rect) -> Tier {
    if area.width < 60 || area.height < 18 {
        Tier::Tiny
    } else if area.width < 80 || area.height < 24 {
        Tier::Small
    } else if area.width < 120 || area.height < 28 {
        Tier::Medium
    } else {
        Tier::Wide
    }
}

/// 主区与详情区宽度分配（62% / 38%，中间留 1 列呼吸缝）。
fn columns(width: u16, main_pct: u32) -> (u16, u16) {
    let w = u32::from(width);
    let gutter = u32::from(width >= 80);
    let main = ((w * main_pct) / 100)
        .min(w.saturating_sub(gutter))
        .max(1.min(w));
    let detail = w.saturating_sub(main + gutter);
    (main as u16, detail as u16)
}

/// 各区域矩形（未使用的区域为零面积矩形，而不是负数）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Regions {
    /// 顶栏（仅小档非空）。
    pub top: Rect,
    /// 左侧导航（保留字段；宽/中档统一使用顶部页签栏，宽度为 0）。
    pub nav: Rect,
    /// 顶部 Tab + 运行状态一体化导航栏（宽/中档 1 行）。
    pub tabs: Rect,
    /// 主工作区（列表）。
    pub main: Rect,
    /// 详情区（宽/中档非空，左侧与 `main` 隔开 1 列呼吸缝）。
    pub detail: Rect,
    /// 底栏（1 行：快捷键 + 通知/焦点）。
    pub bottom: Rect,
}

/// 计算布局。
///
/// 不变量（由单测保证）：
/// - 所有矩形都在 `area` 内；
/// - 任何尺寸下都不 panic、不出现负宽度（`u16` 饱和运算）；
/// - 宽/中档顶部 1 行一体化 Tab + 底部 1 行底栏，工作区两栏 62/38（宽）或 58/42（中）配 1 列间隙。
pub fn compute(area: Rect, tier: Tier) -> Regions {
    let empty = Rect {
        x: area.x,
        y: area.y,
        width: 0,
        height: 0,
    };
    match tier {
        Tier::Wide | Tier::Medium => {
            let tabs_h = 1.min(area.height);
            let bottom_h = 1.min(area.height.saturating_sub(tabs_h));
            let body_y = area.y.saturating_add(tabs_h);
            let body_h = area.height.saturating_sub(tabs_h).saturating_sub(bottom_h);
            let pct = if tier == Tier::Wide { 62 } else { 58 };
            let (main_w, detail_w) = columns(area.width, pct);
            let gutter = u16::from(area.width >= 80);
            let detail_x = area.x.saturating_add(main_w).saturating_add(gutter);
            Regions {
                top: empty,
                nav: empty,
                tabs: Rect {
                    height: tabs_h,
                    ..area
                },
                main: Rect {
                    x: area.x,
                    y: body_y,
                    width: main_w,
                    height: body_h,
                },
                detail: Rect {
                    x: detail_x,
                    y: body_y,
                    width: detail_w,
                    height: body_h,
                },
                bottom: Rect {
                    y: body_y.saturating_add(body_h),
                    height: bottom_h,
                    ..area
                },
            }
        }
        Tier::Small => {
            let top_h = 1.min(area.height);
            let bottom_h = 1.min(area.height.saturating_sub(top_h));
            let body_y = area.y.saturating_add(top_h);
            let body_h = area.height.saturating_sub(top_h).saturating_sub(bottom_h);
            Regions {
                top: Rect {
                    height: top_h,
                    ..area
                },
                nav: empty,
                tabs: empty,
                main: Rect {
                    x: area.x,
                    y: body_y,
                    width: area.width,
                    height: body_h,
                },
                detail: empty,
                bottom: Rect {
                    y: body_y.saturating_add(body_h),
                    height: bottom_h,
                    ..area
                },
            }
        }
        Tier::Tiny => Regions {
            top: empty,
            nav: empty,
            tabs: empty,
            main: area,
            detail: empty,
            bottom: empty,
        },
    }
}

/// 宽档列宽（供测试断言与文档核对；返回 `(0, main_w, detail_w)`）。
pub fn wide_columns(width: u16) -> (u16, u16, u16) {
    let (m, d) = columns(width, 62);
    (0, m, d)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]

    use super::*;

    fn area(w: u16, h: u16) -> Rect {
        Rect {
            x: 0,
            y: 0,
            width: w,
            height: h,
        }
    }

    /// 设计要求覆盖的四种尺寸 + 一批边界尺寸。
    const SIZES: &[(u16, u16)] = &[
        (140, 40),
        (100, 30),
        (70, 22),
        (50, 15),
        (0, 0),
        (1, 1),
        (59, 17),
        (60, 18),
        (79, 23),
        (80, 24),
        (119, 27),
        (120, 28),
        (200, 60),
        (300, 100),
        (120, 5),
        (5, 120),
    ];

    #[test]
    fn tiers_match_design_thresholds() {
        assert_eq!(tier(area(140, 40)), Tier::Wide);
        assert_eq!(tier(area(120, 28)), Tier::Wide);
        assert_eq!(tier(area(100, 30)), Tier::Medium);
        assert_eq!(tier(area(80, 24)), Tier::Medium);
        assert_eq!(tier(area(119, 40)), Tier::Medium);
        assert_eq!(tier(area(70, 22)), Tier::Small);
        assert_eq!(tier(area(79, 40)), Tier::Small, "w<80 走小档");
        assert_eq!(tier(area(200, 23)), Tier::Small, "h<24 走小档");
        assert_eq!(tier(area(50, 15)), Tier::Tiny);
        assert_eq!(tier(area(59, 40)), Tier::Tiny);
        assert_eq!(tier(area(200, 17)), Tier::Tiny);
    }

    #[test]
    fn no_negative_or_overflowing_rects_at_any_size() {
        for &(w, h) in SIZES {
            let a = area(w, h);
            for t in [Tier::Wide, Tier::Medium, Tier::Small, Tier::Tiny] {
                let f = compute(a, t);
                for (name, r) in [
                    ("top", f.top),
                    ("nav", f.nav),
                    ("tabs", f.tabs),
                    ("main", f.main),
                    ("detail", f.detail),
                    ("bottom", f.bottom),
                ] {
                    assert!(
                        r.x.saturating_add(r.width) <= w,
                        "{w}x{h} {t:?} {name} 横向越界: {r:?}"
                    );
                    assert!(
                        r.y.saturating_add(r.height) <= h,
                        "{w}x{h} {t:?} {name} 纵向越界: {r:?}"
                    );
                }
            }
        }
    }

    #[test]
    fn wide_columns_respect_design_ranges() {
        for w in [120u16, 128, 140, 160, 192, 256, 320] {
            let (left, middle, right) = wide_columns(w);
            assert_eq!(left, 0, "w={w} 宽档不再占用左边栏");
            let pct = f64::from(middle) / f64::from(w) * 100.0;
            assert!(
                (60.0..=63.0).contains(&pct),
                "w={w} 主栏 {middle} = {pct:.1}% 应在 ~62%"
            );
            assert_eq!(middle + 1 + right, w, "主栏 + 1列间隙 + 右栏必须占满宽度");
        }
    }

    #[test]
    fn wide_layout_has_two_row_bars_and_three_columns() {
        let f = compute(area(140, 40), Tier::Wide);
        assert_eq!(f.tabs.height, 1, "顶部一体化 Tab 栏 1 行");
        assert_eq!(f.bottom.height, 1, "底栏 1 行");
        assert_eq!(f.nav.width, 0, "宽档统一收进顶部 Tab");
        assert_eq!(f.main.height, f.detail.height);
        assert_eq!(f.main.y, f.detail.y);
        assert_eq!(
            f.detail.x,
            f.main.x + f.main.width + 1,
            "主区与右栏留 1 列间隙"
        );
        assert_eq!(f.main.width + 1 + f.detail.width, 140);
        assert_eq!(f.tabs.height + f.main.height + f.bottom.height, 40);
    }

    #[test]
    fn medium_layout_is_two_columns_with_single_row_tabs() {
        let f = compute(area(100, 30), Tier::Medium);
        assert_eq!(f.tabs.height, 1);
        assert_eq!(f.bottom.height, 1);
        assert_eq!(f.main.width + 1 + f.detail.width, 100);
        assert_eq!(f.tabs.height + f.main.height + f.bottom.height, 30);
        assert_eq!(f.nav.width, 0, "中档不显示左导航");
    }

    #[test]
    fn small_layout_is_single_column() {
        let f = compute(area(70, 22), Tier::Small);
        assert_eq!(f.main.width, 70, "小档单栏占满宽度");
        assert_eq!(f.detail.width, 0);
        assert_eq!(f.nav.width, 0);
        assert_eq!(f.top.height, 1);
        assert_eq!(f.bottom.height, 1);
    }

    #[test]
    fn tiny_layout_uses_whole_area() {
        let f = compute(area(50, 15), Tier::Tiny);
        assert_eq!(f.main.width, 50);
        assert_eq!(f.main.height, 15);
        assert_eq!(f.bottom.width, 0);
    }

    #[test]
    fn degenerate_heights_do_not_underflow() {
        // 高度比顶栏+底栏还小：不得 panic / 不得把 body 算成负高度
        for h in 0u16..6 {
            for t in [Tier::Wide, Tier::Medium, Tier::Small, Tier::Tiny] {
                let f = compute(area(140, h), t);
                assert!(f.top.height <= h);
                assert!(f.bottom.height <= h);
                assert!(f.main.y.saturating_add(f.main.height) <= h);
            }
        }
        for w in 0u16..20 {
            for t in [Tier::Wide, Tier::Medium, Tier::Small, Tier::Tiny] {
                let f = compute(area(w, 40), t);
                assert!(f.nav.width <= w);
                assert!(f.main.width <= w);
                assert!(f.detail.width <= w);
            }
        }
    }
}
