// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
pub const parser = @import("parser.zig");
pub const view = @import("view.zig");

pub const AlertKind = parser.AlertKind;
pub const Align = parser.Align;
pub const Inline = parser.Inline;
pub const ListItem = parser.ListItem;
pub const Block = parser.Block;
pub const Document = parser.Document;
pub const parse = parser.parse;

pub const Theme = view.Theme;
pub const LinkTarget = view.LinkTarget;
pub const CodeBlockView = view.CodeBlockView;
pub const TableCellView = view.TableCellView;
pub const TableView = view.TableView;
pub const ListItemView = view.ListItemView;
pub const ViewBlock = view.ViewBlock;
pub const DocumentView = view.DocumentView;
pub const buildView = view.buildView;

test {
    _ = parser;
    _ = view;
}
