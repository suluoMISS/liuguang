//! Vulkan Video 硬解 + DMA-BUF 导出诊断探针。
//!
//! 用法：
//! `cargo run -p liuguang-vaapi --example vulkan_probe -- <视频> <渲染节点> [--frames N] [--ppm <输出.ppm>]`
use std::io::Write;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use liuguang_vaapi::{VulkanDecoder, VulkanStep};

fn usage() -> ! {
    eprintln!(
        "用法: vulkan_probe <视频> <渲染节点> [--frames N] [--ppm <输出.ppm>]\n\
         例: vulkan_probe ~/Pictures/Wallpapers/柠檬_1.mp4 /dev/dri/renderD129 --frames 600 --ppm /tmp/vk.ppm"
    );
    std::process::exit(2);
}

fn write_ppm(path: &PathBuf, width: u32, height: u32, rgba: &[u8]) -> std::io::Result<()> {
    let mut file = std::fs::File::create(path)?;
    writeln!(file, "P6\n{width} {height}\n255")?;
    let mut rgb = Vec::with_capacity((width as usize) * (height as usize) * 3);
    for px in rgba.chunks_exact(4) {
        rgb.extend_from_slice(&px[..3]);
    }
    file.write_all(&rgb)?;
    Ok(())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args().skip(1);
    let Some(video) = args.next().map(PathBuf::from) else {
        usage();
    };
    let Some(node) = args.next().map(PathBuf::from) else {
        usage();
    };
    let mut frames: usize = 60;
    let mut ppm_out: Option<PathBuf> = None;
    let mut hold_ms: u64 = 0;
    while let Some(flag) = args.next() {
        match flag.as_str() {
            "--frames" => {
                let raw = args.next().unwrap_or_else(|| usage());
                frames = raw.parse().unwrap_or_else(|_| usage());
            }
            "--ppm" => {
                ppm_out = Some(PathBuf::from(args.next().unwrap_or_else(|| usage())));
            }
            "--hold-ms" => {
                let raw = args.next().unwrap_or_else(|| usage());
                hold_ms = raw.parse().unwrap_or_else(|_| usage());
            }
            _ => usage(),
        }
    }

    println!(
        "probe_vulkan_node({}) = {}",
        node.display(),
        liuguang_vaapi::probe_vulkan_node(&node)
    );
    let t0 = Instant::now();
    let mut decoder = VulkanDecoder::open(&video, &node, &[])?;
    let info = decoder.stream_info();
    println!(
        "opened in {:?}: codec={} {}x{} fps={:?} max_slots={}",
        t0.elapsed(),
        decoder.codec_name(),
        info.width,
        info.height,
        info.source_fps,
        decoder.max_slots()
    );

    let decode_start = Instant::now();
    let mut count = 0usize;
    let mut last_pts = Duration::ZERO;
    while count < frames {
        match decoder.next_frame_with_horizon(None)? {
            VulkanStep::Frame { pts, frame } => {
                count += 1;
                last_pts = pts;
                if count == 1 {
                    println!(
                        "first frame: {}x{} fourcc=0x{:08X} modifier=0x{:016X} fds={} strides={:?} offsets={:?}",
                        frame.width,
                        frame.height,
                        frame.fourcc,
                        frame.modifier,
                        frame.object_count(),
                        frame.strides,
                        frame.offsets,
                    );
                }
                drop(frame);
            }
            VulkanStep::Skipped => continue,
            VulkanStep::Ended => {
                decoder.seek_start()?;
            }
        }
    }
    let elapsed = decode_start.elapsed();
    let fps = count as f64 / elapsed.as_secs_f64().max(1e-6);
    println!(
        "decoded {count} frames in {elapsed:?} ({fps:.1} fps), last_pts={last_pts:?}, inflight={}",
        decoder.inflight()
    );

    if let Some(ppm) = ppm_out {
        let (w, h, rgba) = decoder.readback_last_rgba()?;
        write_ppm(&ppm, w, h, &rgba)?;
        println!("wrote PPM {} ({w}x{h})", ppm.display());
    }
    if hold_ms > 0 {
        std::thread::sleep(Duration::from_millis(hold_ms));
    }
    Ok(())
}
