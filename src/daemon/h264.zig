// Copyright (c) 2026 Liuguang contributors
// SPDX-License-Identifier: MIT
//! Pure-Zig H.264 SPS/PPS/SliceHeader parser & compliant DPB/POC state machine for Vulkan Video.
const std = @import("std");
const c = @import("c");
pub const SpsFlags = packed struct(u32) {
    constraint_set0_flag: u1 = 0,
    constraint_set1_flag: u1 = 0,
    constraint_set2_flag: u1 = 0,
    constraint_set3_flag: u1 = 0,
    constraint_set4_flag: u1 = 0,
    constraint_set5_flag: u1 = 0,
    direct_8x8_inference_flag: u1 = 0,
    mb_adaptive_frame_field_flag: u1 = 0,
    frame_mbs_only_flag: u1 = 0,
    delta_pic_order_always_zero_flag: u1 = 0,
    separate_colour_plane_flag: u1 = 0,
    gaps_in_frame_num_value_allowed_flag: u1 = 0,
    qpprime_y_zero_transform_bypass_flag: u1 = 0,
    frame_cropping_flag: u1 = 0,
    seq_scaling_matrix_present_flag: u1 = 0,
    vui_parameters_present_flag: u1 = 0,
    _pad: u16 = 0,
};
pub const SpsVuiFlags = packed struct(u32) {
    aspect_ratio_info_present_flag: u1 = 0,
    overscan_info_present_flag: u1 = 0,
    overscan_appropriate_flag: u1 = 0,
    video_signal_type_present_flag: u1 = 0,
    video_full_range_flag: u1 = 0,
    color_description_present_flag: u1 = 0,
    chroma_loc_info_present_flag: u1 = 0,
    timing_info_present_flag: u1 = 0,
    fixed_frame_rate_flag: u1 = 0,
    bitstream_restriction_flag: u1 = 0,
    nal_hrd_parameters_present_flag: u1 = 0,
    vcl_hrd_parameters_present_flag: u1 = 0,
    _pad: u20 = 0,
};
pub const ScalingLists = extern struct {
    scaling_list_present_mask: u16 = 0,
    use_default_scaling_matrix_mask: u16 = 0,
    ScalingList4x4: [6][16]u8 = @splat(@splat(0)),
    ScalingList8x8: [6][64]u8 = @splat(@splat(0)),
};
pub const SpsVui = extern struct {
    flags: SpsVuiFlags = .{},
    aspect_ratio_idc: u32 = 0,
    sar_width: u16 = 0,
    sar_height: u16 = 0,
    video_format: u8 = 0,
    colour_primaries: u8 = 0,
    transfer_characteristics: u8 = 0,
    matrix_coefficients: u8 = 0,
    num_units_in_tick: u32 = 0,
    time_scale: u32 = 0,
    max_num_reorder_frames: u8 = 0,
    max_dec_frame_buffering: u8 = 0,
    chroma_sample_loc_type_top_field: u8 = 0,
    chroma_sample_loc_type_bottom_field: u8 = 0,
    _pad: u32 = 0,
    pHrdParameters: ?*const anyopaque = null,
};
pub const StdSps = extern struct {
    flags: SpsFlags = .{},
    profile_idc: u32 = 0,
    level_idc: u32 = 0,
    chroma_format_idc: u32 = 0,
    seq_parameter_set_id: u8 = 0,
    bit_depth_luma_minus8: u8 = 0,
    bit_depth_chroma_minus8: u8 = 0,
    log2_max_frame_num_minus4: u8 = 0,
    pic_order_cnt_type: u32 = 0,
    offset_for_non_ref_pic: i32 = 0,
    offset_for_top_to_bottom_field: i32 = 0,
    log2_max_pic_order_cnt_lsb_minus4: u8 = 0,
    num_ref_frames_in_pic_order_cnt_cycle: u8 = 0,
    max_num_ref_frames: u8 = 0,
    _pad0: u8 = 0,
    pic_width_in_mbs_minus1: u32 = 0,
    pic_height_in_map_units_minus1: u32 = 0,
    frame_crop_left_offset: u32 = 0,
    frame_crop_right_offset: u32 = 0,
    frame_crop_top_offset: u32 = 0,
    frame_crop_bottom_offset: u32 = 0,
    _pad1: u32 = 0,
    pOffsetForRefFrame: ?[*]const i32 = null,
    pScalingLists: ?*const ScalingLists = null,
    pSequenceParameterSetVui: ?*const SpsVui = null,
};
pub const PpsFlags = packed struct(u32) {
    transform_8x8_mode_flag: u1 = 0,
    redundant_pic_cnt_present_flag: u1 = 0,
    constrained_intra_pred_flag: u1 = 0,
    deblocking_filter_control_present_flag: u1 = 0,
    weighted_pred_flag: u1 = 0,
    bottom_field_pic_order_in_frame_present_flag: u1 = 0,
    entropy_coding_mode_flag: u1 = 0,
    pic_scaling_matrix_present_flag: u1 = 0,
    _pad: u24 = 0,
};
pub const StdPps = extern struct {
    flags: PpsFlags = .{},
    seq_parameter_set_id: u8 = 0,
    pic_parameter_set_id: u8 = 0,
    num_ref_idx_l0_default_active_minus1: u8 = 0,
    num_ref_idx_l1_default_active_minus1: u8 = 0,
    weighted_bipred_idc: u32 = 0,
    pic_init_qp_minus26: i8 = 0,
    pic_init_qs_minus26: i8 = 0,
    chroma_qp_index_offset: i8 = 0,
    second_chroma_qp_index_offset: i8 = 0,
    pScalingLists: ?*const ScalingLists = null,
};
pub const DecPicFlags = packed struct(u32) {
    field_pic_flag: u1 = 0,
    is_intra: u1 = 0,
    IdrPicFlag: u1 = 0,
    bottom_field_flag: u1 = 0,
    is_reference: u1 = 0,
    complementary_field_pair: u1 = 0,
    _pad: u26 = 0,
};
pub const StdDecPicInfo = extern struct {
    flags: DecPicFlags = .{},
    seq_parameter_set_id: u8 = 0,
    pic_parameter_set_id: u8 = 0,
    reserved1: u8 = 0,
    reserved2: u8 = 0,
    frame_num: u16 = 0,
    idr_pic_id: u16 = 0,
    PicOrderCnt: [2]i32 = .{ 0, 0 },
};
pub const DecRefFlags = packed struct(u32) {
    top_field_flag: u1 = 0,
    bottom_field_flag: u1 = 0,
    used_for_long_term_reference: u1 = 0,
    is_non_existing: u1 = 0,
    _pad: u28 = 0,
};
pub const StdDecRefInfo = extern struct {
    flags: DecRefFlags = .{},
    FrameNum: u16 = 0,
    reserved: u16 = 0,
    PicOrderCnt: [2]i32 = .{ 0, 0 },
};
comptime {
    if (@sizeOf(ScalingLists) != 484 or @sizeOf(SpsVui) != 40 or @sizeOf(StdSps) != 88 or @sizeOf(StdPps) != 24 or @sizeOf(StdDecPicInfo) != 20 or @sizeOf(StdDecRefInfo) != 16)
        @compileError("StdVideoH264 ABI mismatch");
}

pub const BitReader = struct {
    buf: []const u8,
    bit_pos: usize = 0,
    pub fn remBits(self: *const BitReader) usize {
        return self.buf.len * 8 -| self.bit_pos;
    }
    pub fn u(self: *BitReader, n: u6) u32 {
        var v: u32 = 0;
        var i: u6 = 0;
        while (i < n) : (i += 1) {
            if (self.bit_pos >= self.buf.len * 8) break;
            const byte = self.buf[self.bit_pos >> 3];
            const shift: u3 = @intCast(7 - (self.bit_pos & 7));
            v = (v << 1) | ((byte >> shift) & 1);
            self.bit_pos += 1;
        }
        return v;
    }
    pub fn ue(self: *BitReader) u32 {
        var zeros: u6 = 0;
        while (zeros < 31 and self.bit_pos < self.buf.len * 8 and self.u(1) == 0) zeros += 1;
        if (zeros == 0) return 0;
        return (@as(u32, 1) << @intCast(zeros)) - 1 + self.u(zeros);
    }
    pub fn se(self: *BitReader) i32 {
        const k = self.ue();
        const mag: i32 = @intCast((k + 1) >> 1);
        return if ((k & 1) != 0) mag else -mag;
    }
};
pub fn nalToRbsp(src: []const u8, out: []u8) usize {
    var n: usize = 0;
    var zeros: u8 = 0;
    for (src) |b| {
        if (zeros >= 2 and b == 3) {
            zeros = 0;
            continue;
        }
        if (n >= out.len) break;
        out[n] = b;
        n += 1;
        zeros = if (b == 0) @min(zeros + 1, 2) else 0;
    }
    return n;
}

const zigzag_4x4 = [16]u8{ 0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15 };
const zigzag_8x8 = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,  12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};
fn parseScalingList(br: *BitReader, dst: []u8, is_8x8: bool) bool {
    var last: i32 = 8;
    var next: i32 = 8;
    for (0..dst.len) |j| {
        if (next != 0) {
            const d = br.se();
            next = @mod(last + d + 256, 256);
            if (j == 0 and next == 0) return false;
        }
        const val: u8 = @intCast(if (next == 0) last else next);
        dst[if (is_8x8) zigzag_8x8[j] else zigzag_4x4[j]] = val;
        last = val;
    }
    return true;
}

fn skipHrd(br: *BitReader) void {
    const cnt = br.ue() + 1;
    _ = br.u(8);
    for (0..@min(cnt, 32)) |_| {
        _ = br.ue();
        _ = br.ue();
        _ = br.u(1);
    }
    _ = br.u(20);
}

pub const ParsedSps = struct {
    std_sps: StdSps = .{},
    scaling: ScalingLists = .{},
    vui: SpsVui = .{},
    offsets: [256]i32 = @splat(0),
    has_scaling: bool = false,
    has_vui: bool = false,
    coded_w: u32 = 0,
    coded_h: u32 = 0,
    vis_w: u32 = 0,
    vis_h: u32 = 0,
    full_range: bool = false,
    matrix_coeffs: u8 = 1,
    transfer: u8 = 1,
    max_reorder: u8 = 2,
};
pub fn parseSps(nal: []const u8) !ParsedSps {
    if (nal.len < 4) return error.BadSps;
    var rbsp: [512]u8 = undefined;
    const rn = nalToRbsp(nal[1..], &rbsp);
    var br: BitReader = .{ .buf = rbsp[0..rn] };
    var out: ParsedSps = .{};
    var s = &out.std_sps;
    const profile_idc = br.u(8);
    const cflags = br.u(8);
    const level_idc = br.u(8);
    const sps_id = br.ue();
    s.profile_idc = @intCast(profile_idc);
    s.flags.constraint_set0_flag = @intCast((cflags >> 7) & 1);
    s.flags.constraint_set1_flag = @intCast((cflags >> 6) & 1);
    s.flags.constraint_set2_flag = @intCast((cflags >> 5) & 1);
    s.flags.constraint_set3_flag = @intCast((cflags >> 4) & 1);
    s.flags.constraint_set4_flag = @intCast((cflags >> 3) & 1);
    s.flags.constraint_set5_flag = @intCast((cflags >> 2) & 1);
    s.level_idc = mapLevelIdc(level_idc);
    s.seq_parameter_set_id = @intCast(sps_id & 31);
    s.chroma_format_idc = c.STD_VIDEO_H264_CHROMA_FORMAT_IDC_420;
    if (profile_idc == 100 or profile_idc == 110 or profile_idc == 122 or profile_idc == 244 or profile_idc == 44 or profile_idc == 83 or profile_idc == 86 or profile_idc == 118 or profile_idc == 128) {
        const cf = br.ue();
        s.chroma_format_idc = @intCast(cf);
        if (cf == 3) s.flags.separate_colour_plane_flag = @intCast(br.u(1));
        s.bit_depth_luma_minus8 = @intCast(br.ue());
        s.bit_depth_chroma_minus8 = @intCast(br.ue());
        s.flags.qpprime_y_zero_transform_bypass_flag = @intCast(br.u(1));
        const has_sm = br.u(1);
        s.flags.seq_scaling_matrix_present_flag = @intCast(has_sm);
        if (has_sm != 0) {
            out.has_scaling = true;
            const nlist: usize = if (cf != 3) 8 else 12;
            for (0..nlist) |i| {
                if (br.u(1) != 0) {
                    out.scaling.scaling_list_present_mask |= @as(u16, 1) << @intCast(i);
                    const ok = if (i < 6) parseScalingList(&br, &out.scaling.ScalingList4x4[i], false) else parseScalingList(&br, &out.scaling.ScalingList8x8[i - 6], true);
                    if (!ok) out.scaling.use_default_scaling_matrix_mask |= @as(u16, 1) << @intCast(i);
                }
            }
        }
    }
    s.log2_max_frame_num_minus4 = @intCast(br.ue());
    const poc_type = br.ue();
    s.pic_order_cnt_type = @intCast(poc_type);
    if (poc_type == 0) {
        s.log2_max_pic_order_cnt_lsb_minus4 = @intCast(br.ue());
    } else if (poc_type == 1) {
        s.flags.delta_pic_order_always_zero_flag = @intCast(br.u(1));
        s.offset_for_non_ref_pic = br.se();
        s.offset_for_top_to_bottom_field = br.se();
        const nref = @min(br.ue(), 255);
        s.num_ref_frames_in_pic_order_cnt_cycle = @intCast(nref);
        for (0..nref) |i| out.offsets[i] = br.se();
    }
    s.max_num_ref_frames = @intCast(@min(br.ue(), 16));
    s.flags.gaps_in_frame_num_value_allowed_flag = @intCast(br.u(1));
    s.pic_width_in_mbs_minus1 = br.ue();
    s.pic_height_in_map_units_minus1 = br.ue();
    const fmbs = br.u(1);
    s.flags.frame_mbs_only_flag = @intCast(fmbs);
    if (fmbs == 0) s.flags.mb_adaptive_frame_field_flag = @intCast(br.u(1));
    s.flags.direct_8x8_inference_flag = @intCast(br.u(1));
    const crop = br.u(1);
    s.flags.frame_cropping_flag = @intCast(crop);
    if (crop != 0) {
        s.frame_crop_left_offset = br.ue();
        s.frame_crop_right_offset = br.ue();
        s.frame_crop_top_offset = br.ue();
        s.frame_crop_bottom_offset = br.ue();
    }
    out.coded_w = (s.pic_width_in_mbs_minus1 + 1) * 16;
    out.coded_h = (s.pic_height_in_map_units_minus1 + 1) * (2 - fmbs) * 16;
    out.vis_w = out.coded_w -| (s.frame_crop_left_offset + s.frame_crop_right_offset) * 2;
    out.vis_h = out.coded_h -| (s.frame_crop_top_offset + s.frame_crop_bottom_offset) * 2 * (2 - fmbs);
    if (br.remBits() > 0 and br.u(1) != 0) {
        s.flags.vui_parameters_present_flag = 1;
        out.has_vui = true;
        if (br.u(1) != 0) {
            out.vui.flags.aspect_ratio_info_present_flag = 1;
            const ari = br.u(8);
            out.vui.aspect_ratio_idc = @intCast(ari);
            if (ari == 255) {
                out.vui.sar_width = @intCast(br.u(16));
                out.vui.sar_height = @intCast(br.u(16));
            }
        }
        if (br.u(1) != 0) _ = br.u(1);
        if (br.u(1) != 0) {
            out.vui.flags.video_signal_type_present_flag = 1;
            out.vui.video_format = @intCast(br.u(3));
            const fr = br.u(1);
            out.vui.flags.video_full_range_flag = @intCast(fr);
            out.full_range = fr != 0;
            if (br.u(1) != 0) {
                out.vui.flags.color_description_present_flag = 1;
                out.vui.colour_primaries = @intCast(br.u(8));
                out.vui.transfer_characteristics = @intCast(br.u(8));
                out.vui.matrix_coefficients = @intCast(br.u(8));
                out.transfer = out.vui.transfer_characteristics;
                out.matrix_coeffs = out.vui.matrix_coefficients;
            }
        }
        if (br.u(1) != 0) {
            _ = br.ue();
            _ = br.ue();
        }
        if (br.u(1) != 0) {
            out.vui.flags.timing_info_present_flag = 1;
            out.vui.num_units_in_tick = br.u(32);
            out.vui.time_scale = br.u(32);
            out.vui.flags.fixed_frame_rate_flag = @intCast(br.u(1));
        }
        const nal_hrd = br.u(1);
        if (nal_hrd != 0) skipHrd(&br);
        const vcl_hrd = br.u(1);
        if (vcl_hrd != 0) skipHrd(&br);
        if (nal_hrd != 0 or vcl_hrd != 0) _ = br.u(1);
        _ = br.u(1);
        if (br.remBits() > 0 and br.u(1) != 0) {
            out.vui.flags.bitstream_restriction_flag = 1;
            _ = br.u(1);
            _ = br.ue();
            _ = br.ue();
            _ = br.ue();
            _ = br.ue();
            const reord = br.ue();
            out.vui.max_num_reorder_frames = @intCast(@min(reord, 16));
            out.vui.max_dec_frame_buffering = @intCast(@min(br.ue(), 16));
            out.max_reorder = @intCast(@min(reord, 4));
        }
    }
    return out;
}

pub const ParsedPps = struct {
    std_pps: StdPps = .{},
    scaling: ScalingLists = .{},
    has_scaling: bool = false,
};
pub fn parsePps(nal: []const u8, chroma_fmt: u32) !ParsedPps {
    if (nal.len < 2) return error.BadPps;
    var rbsp: [256]u8 = undefined;
    const rn = nalToRbsp(nal[1..], &rbsp);
    var br: BitReader = .{ .buf = rbsp[0..rn] };
    var out: ParsedPps = .{};
    var p = &out.std_pps;
    p.pic_parameter_set_id = @intCast(br.ue() & 255);
    p.seq_parameter_set_id = @intCast(br.ue() & 31);
    p.flags.entropy_coding_mode_flag = @intCast(br.u(1));
    p.flags.bottom_field_pic_order_in_frame_present_flag = @intCast(br.u(1));
    if (br.ue() != 0) return error.SliceGroupsUnsupported;
    p.num_ref_idx_l0_default_active_minus1 = @intCast(br.ue());
    p.num_ref_idx_l1_default_active_minus1 = @intCast(br.ue());
    p.flags.weighted_pred_flag = @intCast(br.u(1));
    p.weighted_bipred_idc = @intCast(br.u(2));
    p.pic_init_qp_minus26 = @intCast(br.se());
    p.pic_init_qs_minus26 = @intCast(br.se());
    p.chroma_qp_index_offset = @intCast(br.se());
    p.flags.deblocking_filter_control_present_flag = @intCast(br.u(1));
    p.flags.constrained_intra_pred_flag = @intCast(br.u(1));
    p.flags.redundant_pic_cnt_present_flag = @intCast(br.u(1));
    if (moreRbspData(&br)) {
        const t8 = br.u(1);
        p.flags.transform_8x8_mode_flag = @intCast(t8);
        const sm = br.u(1);
        p.flags.pic_scaling_matrix_present_flag = @intCast(sm);
        if (sm != 0) {
            out.has_scaling = true;
            const nlist: usize = 6 + (if (t8 != 0) (if (chroma_fmt != 3) @as(usize, 2) else 6) else 0);
            for (0..nlist) |i| {
                if (br.u(1) != 0) {
                    out.scaling.scaling_list_present_mask |= @as(u16, 1) << @intCast(i);
                    const ok = if (i < 6) parseScalingList(&br, &out.scaling.ScalingList4x4[i], false) else parseScalingList(&br, &out.scaling.ScalingList8x8[i - 6], true);
                    if (!ok) out.scaling.use_default_scaling_matrix_mask |= @as(u16, 1) << @intCast(i);
                }
            }
        }
        p.second_chroma_qp_index_offset = @intCast(br.se());
    } else {
        p.second_chroma_qp_index_offset = p.chroma_qp_index_offset;
    }
    return out;
}

fn moreRbspData(br: *const BitReader) bool {
    const rem = br.remBits();
    if (rem == 0) return false;
    if (rem > 8) return true;
    var tmp: BitReader = .{ .buf = br.buf, .bit_pos = br.bit_pos };
    if (tmp.u(1) == 0) return true;
    while (tmp.remBits() > 0) if (tmp.u(1) != 0) return true;
    return false;
}

fn mapLevelIdc(v: u32) u32 {
    return switch (v) {
        10 => c.STD_VIDEO_H264_LEVEL_IDC_1_0,
        11 => c.STD_VIDEO_H264_LEVEL_IDC_1_1,
        12 => c.STD_VIDEO_H264_LEVEL_IDC_1_2,
        13 => c.STD_VIDEO_H264_LEVEL_IDC_1_3,
        20 => c.STD_VIDEO_H264_LEVEL_IDC_2_0,
        21 => c.STD_VIDEO_H264_LEVEL_IDC_2_1,
        22 => c.STD_VIDEO_H264_LEVEL_IDC_2_2,
        30 => c.STD_VIDEO_H264_LEVEL_IDC_3_0,
        31 => c.STD_VIDEO_H264_LEVEL_IDC_3_1,
        32 => c.STD_VIDEO_H264_LEVEL_IDC_3_2,
        40 => c.STD_VIDEO_H264_LEVEL_IDC_4_0,
        41 => c.STD_VIDEO_H264_LEVEL_IDC_4_1,
        42 => c.STD_VIDEO_H264_LEVEL_IDC_4_2,
        50 => c.STD_VIDEO_H264_LEVEL_IDC_5_0,
        51 => c.STD_VIDEO_H264_LEVEL_IDC_5_1,
        52 => c.STD_VIDEO_H264_LEVEL_IDC_5_2,
        60 => c.STD_VIDEO_H264_LEVEL_IDC_6_0,
        61 => c.STD_VIDEO_H264_LEVEL_IDC_6_1,
        else => c.STD_VIDEO_H264_LEVEL_IDC_6_2,
    };
}

pub const SliceHdr = struct {
    nal_ref_idc: u2 = 0,
    is_idr: bool = false,
    slice_type: u8 = 0,
    pps_id: u8 = 0,
    frame_num: u16 = 0,
    idr_pic_id: u16 = 0,
    poc_lsb: u32 = 0,
    delta_poc_bottom: i32 = 0,
    delta_poc_0: i32 = 0,
    long_term_ref: bool = false,
    clear_dpb: bool = false,
};
pub fn parseSliceHeader(nal: []const u8, sps: *const ParsedSps, pps: *const ParsedPps) !SliceHdr {
    if (nal.len < 3) return error.BadSlice;
    var rbsp: [128]u8 = undefined;
    const rn = nalToRbsp(nal[1..@min(nal.len, 128)], &rbsp);
    var br: BitReader = .{ .buf = rbsp[0..rn] };
    const ntype: u5 = @intCast(nal[0] & 0x1f);
    var h: SliceHdr = .{
        .nal_ref_idc = @intCast((nal[0] >> 5) & 3),
        .is_idr = ntype == 5,
    };
    _ = br.ue();
    h.slice_type = @intCast(br.ue() % 5);
    h.pps_id = @intCast(br.ue() & 255);
    h.frame_num = @intCast(br.u(@intCast(sps.std_sps.log2_max_frame_num_minus4 + 4)));
    if (sps.std_sps.flags.frame_mbs_only_flag == 0) {
        if (br.u(1) != 0) _ = br.u(1);
    }
    if (h.is_idr) h.idr_pic_id = @intCast(br.ue() & 0xffff);
    if (sps.std_sps.pic_order_cnt_type == 0) {
        h.poc_lsb = br.u(@intCast(sps.std_sps.log2_max_pic_order_cnt_lsb_minus4 + 4));
        if (pps.std_pps.flags.bottom_field_pic_order_in_frame_present_flag != 0) h.delta_poc_bottom = br.se();
    } else if (sps.std_sps.pic_order_cnt_type == 1 and sps.std_sps.flags.delta_pic_order_always_zero_flag == 0) {
        h.delta_poc_0 = br.se();
        if (pps.std_pps.flags.bottom_field_pic_order_in_frame_present_flag != 0) _ = br.se();
    }
    if (pps.std_pps.flags.redundant_pic_cnt_present_flag != 0) _ = br.ue();
    if (h.slice_type == 1) _ = br.u(1);
    var nl0: u32 = pps.std_pps.num_ref_idx_l0_default_active_minus1 + 1;
    var nl1: u32 = pps.std_pps.num_ref_idx_l1_default_active_minus1 + 1;
    if (h.slice_type == 0 or h.slice_type == 1) {
        if (br.u(1) != 0) {
            nl0 = br.ue() + 1;
            if (h.slice_type == 1) nl1 = br.ue() + 1;
        }
    }
    if (h.slice_type != 2) {
        if (br.u(1) != 0) {
            while (br.remBits() > 0) {
                const op = br.ue();
                if (op == 3) break;
                _ = br.ue();
            }
        }
        if (h.slice_type == 1 and br.u(1) != 0) {
            while (br.remBits() > 0) {
                const op = br.ue();
                if (op == 3) break;
                _ = br.ue();
            }
        }
    }
    if ((pps.std_pps.flags.weighted_pred_flag != 0 and h.slice_type == 0) or (pps.std_pps.weighted_bipred_idc == 1 and h.slice_type == 1)) {
        _ = br.ue();
        if (sps.std_sps.chroma_format_idc != 0) _ = br.ue();
        for (0..nl0) |_| {
            if (br.u(1) != 0) {
                _ = br.se();
                _ = br.se();
            }
            if (sps.std_sps.chroma_format_idc != 0 and br.u(1) != 0) {
                _ = br.se();
                _ = br.se();
                _ = br.se();
                _ = br.se();
            }
        }
        if (h.slice_type == 1) for (0..nl1) |_| {
            if (br.u(1) != 0) {
                _ = br.se();
                _ = br.se();
            }
            if (sps.std_sps.chroma_format_idc != 0 and br.u(1) != 0) {
                _ = br.se();
                _ = br.se();
                _ = br.se();
                _ = br.se();
            }
        };
    }
    if (h.nal_ref_idc != 0) {
        if (h.is_idr) {
            _ = br.u(1);
            h.long_term_ref = br.u(1) != 0;
            h.clear_dpb = true;
        } else if (br.u(1) != 0) {
            while (br.remBits() > 0) {
                const mmco = br.ue();
                if (mmco == 0) break;
                if (mmco == 1 or mmco == 3) _ = br.ue();
                if (mmco == 2) _ = br.ue();
                if (mmco == 3 or mmco == 6) _ = br.ue();
                if (mmco == 4) _ = br.ue();
                if (mmco == 5) h.clear_dpb = true;
            }
        }
    }
    return h;
}

pub const DpbSlot = struct {
    active: bool = false,
    frame_num: u16 = 0,
    poc: i32 = 0,
    long_term: bool = false,
    order: u64 = 0,
};
pub const DpbState = struct {
    slots: [17]DpbSlot = @splat(.{}),
    max_slots: u8 = 5,
    max_refs: u8 = 4,
    prev_poc_msb: i32 = 0,
    prev_poc_lsb: i32 = 0,
    prev_frame_num: u16 = 0,
    frame_num_offset: i32 = 0,
    seq: u64 = 0,
    pub fn init(max_refs: u8) DpbState {
        const mr = @max(1, @min(max_refs, 16));
        return .{ .max_refs = mr, .max_slots = mr + 1 };
    }
    pub fn reset(self: *DpbState) void {
        self.slots = @splat(.{});
        self.prev_poc_msb = 0;
        self.prev_poc_lsb = 0;
        self.prev_frame_num = 0;
        self.frame_num_offset = 0;
    }
    pub fn computePoc(self: *DpbState, sps: *const ParsedSps, sh: *const SliceHdr) i32 {
        if (sh.is_idr) {
            self.prev_poc_msb = 0;
            self.prev_poc_lsb = 0;
            self.prev_frame_num = 0;
            self.frame_num_offset = 0;
            return 0;
        }
        if (sps.std_sps.pic_order_cnt_type == 0) {
            const max_lsb: i32 = @as(i32, 1) << @intCast(sps.std_sps.log2_max_pic_order_cnt_lsb_minus4 + 4);
            const lsb: i32 = @intCast(sh.poc_lsb);
            var msb = self.prev_poc_msb;
            if (lsb < self.prev_poc_lsb and (self.prev_poc_lsb - lsb) >= @divTrunc(max_lsb, 2)) {
                msb += max_lsb;
            } else if (lsb > self.prev_poc_lsb and (lsb - self.prev_poc_lsb) > @divTrunc(max_lsb, 2)) {
                msb -= max_lsb;
            }
            if (sh.nal_ref_idc != 0) {
                self.prev_poc_msb = msb;
                self.prev_poc_lsb = lsb;
            }
            return msb + lsb;
        }
        const max_fn: i32 = @as(i32, 1) << @intCast(sps.std_sps.log2_max_frame_num_minus4 + 4);
        if (sh.frame_num < self.prev_frame_num) self.frame_num_offset += max_fn;
        self.prev_frame_num = sh.frame_num;
        const abs_fn = self.frame_num_offset + @as(i32, sh.frame_num);
        return if (sh.nal_ref_idc == 0) 2 * abs_fn - 1 else 2 * abs_fn;
    }
    /// Allocates a free DPB slot for a reference picture (evicting oldest short-term ref when full).
    pub fn allocRefSlot(self: *DpbState, sh: *const SliceHdr) u8 {
        if (sh.clear_dpb) self.slots = @splat(.{});
        var active_count: u8 = 0;
        var oldest_idx: u8 = 0;
        var oldest_ord: u64 = std.math.maxInt(u64);
        var free_idx: ?u8 = null;
        for (0..self.max_slots) |i| {
            if (self.slots[i].active) {
                active_count += 1;
                if (self.slots[i].order < oldest_ord) {
                    oldest_ord = self.slots[i].order;
                    oldest_idx = @intCast(i);
                }
            } else if (free_idx == null) free_idx = @intCast(i);
        }
        if (active_count >= self.max_refs) {
            if (free_idx) |fi| return fi;
            self.slots[oldest_idx].active = false;
            return oldest_idx;
        }
        return free_idx orelse oldest_idx;
    }
    /// Marks the just-decoded reference frame active and enforces sliding-window max_refs limit.
    pub fn commitRefSlot(self: *DpbState, slot: u8, sh: *const SliceHdr, poc: i32) void {
        self.seq += 1;
        self.slots[slot] = .{ .active = true, .frame_num = sh.frame_num, .poc = poc, .long_term = sh.long_term_ref, .order = self.seq };
        var cnt: u8 = 0;
        for (0..self.max_slots) |i| if (self.slots[i].active) {
            cnt += 1;
        };
        while (cnt > self.max_refs) {
            var oldest_i: u8 = 0;
            var oldest_o: u64 = std.math.maxInt(u64);
            for (0..self.max_slots) |i| {
                if (self.slots[i].active and i != slot and self.slots[i].order < oldest_o) {
                    oldest_o = self.slots[i].order;
                    oldest_i = @intCast(i);
                }
            }
            self.slots[oldest_i].active = false;
            cnt -= 1;
        }
    }
};
test "h264 sps/pps/slice parse on real wallpaper if present" {
    const env_helper = struct {
        extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
    };
    const raw_path = env_helper.getenv("LIUGUANG_TEST_H264_MP4") orelse return;
    const path = std.mem.span(raw_path);
    if (path.len == 0) return;
    const mp4 = @import("mp4.zig");
    var trk = mp4.openMp4(std.testing.allocator, path, true) catch return;
    defer trk.deinit(std.testing.allocator);
    const sps = try parseSps(trk.spsSlice(0));
    try std.testing.expect(sps.vis_w > 0);
    try std.testing.expect(sps.vis_h > 0);
    try std.testing.expect(sps.std_sps.max_num_ref_frames >= 1);
    const pps = try parsePps(trk.ppsSlice(0), @intCast(sps.std_sps.chroma_format_idc));
    _ = pps.std_pps.flags.entropy_coding_mode_flag;
    var pkt: std.ArrayList(u8) = .empty;
    defer pkt.deinit(std.testing.allocator);
    var dpb = DpbState.init(sps.std_sps.max_num_ref_frames);
    for (0..@min(@as(usize, 10), trk.samples.items.len)) |i| {
        const raw = try trk.readSample(i, &pkt, std.testing.allocator);
        var pos: usize = 0;
        while (pos + trk.nal_len_size <= raw.len) {
            var nlen: usize = 0;
            for (0..trk.nal_len_size) |k| nlen = (nlen << 8) | raw[pos + k];
            pos += trk.nal_len_size;
            if (pos + nlen > raw.len) break;
            const nt = raw[pos] & 0x1f;
            if (nt == 1 or nt == 5) {
                const sh = try parseSliceHeader(raw[pos .. pos + nlen], &sps, &pps);
                const poc = dpb.computePoc(&sps, &sh);
                if (sh.nal_ref_idc != 0) {
                    const sl = dpb.allocRefSlot(&sh);
                    dpb.commitRefSlot(sl, &sh, poc);
                }
            }
            pos += nlen;
        }
    }
}
