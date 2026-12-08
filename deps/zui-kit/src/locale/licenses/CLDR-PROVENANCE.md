# CLDR script direction data

The `rtl_scripts` table in `src/locale/cldr.zig` holds the 37 script identifiers whose field 6
(RTL) is `YES` in Unicode CLDR `common/properties/scriptMetadata.txt`, retrieved
2026-09-29. Only these factual identifiers are transcribed; no upstream program
or font is incorporated. Explicit script direction takes precedence.

Source: https://github.com/unicode-org/cldr/blob/main/common/properties/scriptMetadata.txt
Raw source: https://raw.githubusercontent.com/unicode-org/cldr/main/common/properties/scriptMetadata.txt
Source SHA-256: `bb9e789af929c5db67ffcd3e47e3a58f6187686fe4c72fb8203cbe7098715a56`.

# CLDR language direction and likely script data

The `rtl_languages` table in `src/locale/cldr.zig` and the `src/locale/likely-scripts.txt` table
are CLDR 44 data. They were derived mechanically, on 2026-10-11,
from the tables which `unic-langid-impl` 0.9.6 generated from the CLDR JSON
distribution (`likelySubtags.json` and `cldr-misc-full` `main/*/layout.json`).
Only factual identifiers are transcribed. No program text of `unic-langid-impl`
is incorporated, and the crate is not a dependency. The `cldr-misc-full` notice
which that crate ships names the data license `Unicode-DFS-2016`
(Copyright © 1991-2023 Unicode, Inc.).

Source tables: `src/likelysubtags/tables.rs` (`LANG_ONLY`, `LANG_REGION`,
`LANG_SCRIPT`) and `src/layout_table.rs` (`LANGS_CHARACTER_DIRECTION_RTL`,
`SCRIPTS_CHARACTER_DIRECTION_LTR`) of
https://github.com/zbraniecki/unic-locale, revision
`4f37b35b55ab2354319abe11db6e84fe83abe895`, path `unic-langid-impl`
(MIT OR Apache-2.0).

Derivation rules:

- `src/locale/likely-scripts.txt` has one default record for each language for which the three
  source tables together give more than one script. The script of the default
  record is the script of the `LANG_ONLY` entry. A region record is added for
  each `LANG_REGION` entry of such a language whose script is not the default
  script. A language with one script has no record, and no script is inferred
  for it. The table has 312 languages and 366 records; each record is 11 bytes
  followed by a line feed.
- `rtl_languages` is `LANGS_CHARACTER_DIRECTION_RTL` (29 languages) less the
  languages whose likely script is in `SCRIPTS_CHARACTER_DIRECTION_LTR` for the
  language alone and for each region (`ff` and `bm`). 27 languages stay.

License: Unicode License V3, retained unmodified as `Unicode-3.0.txt` from
https://raw.githubusercontent.com/unicode-org/cldr/main/LICENSE
(SHA-256 `65eb33419e22a297550a811b5b535f5e532f9a7e0114b516c0ea18afd53c3804`).
`build.zig` exposes `notices(b, dir)` so downstream packaging retains this notice.
This data does not promise bundled glyph coverage for every script; glyph coverage
is a separately tested font-resource concern.

# ICU4X data tables (`src/locale/icu_tables.zig`)

`src/locale/icu_tables.zig` holds locale fallback, cardinal plural and decimal data for the
catalog runtime (`SPEC.md`, module `locale`). The data is ICU4X 2.3 data from CLDR 48.2.1
(ICU export `release-78.1rc`). License: Unicode License V3 (`Unicode-3.0.txt`).

Upstream packages:

| Package | Version | crates.io checksum |
|---|---|---|
| `icu_locale_fallback_data` | 2.3.0 | `decf2a22ec8fa68f1a0c1129a3f8583f8f8bc24e8b9ccbe98ead99f62a4dc3a8` |
| `icu_plurals_data` | 2.3.0 | `1251aa39a95e1333888e499b1263e1c196447a28948acf5bdabd82c046f153bf` |
| `icu_decimal_data` | 2.3.0 | `e4c887fc7d4c297cf3f9436864af9e3dba7f8be9415a6c2a7f392f3b1636298c` |

Trimmed input tables (SHA-256):

| Table | SHA-256 |
|---|---|
| `locale.rs` | `08e299889d97b300056ebc0e258aec73373af64dc50dbf274c12ddd3b6b4f0eb` |
| `plurals.rs` | `d7ad5f2052da3afa101b0e041f3040179fdb6f244bcce2457e804528ca94e84d` |
| `decimal.rs` | `5233bcd21db61d0df92e9094683f26dd22aa6d21cf37aa597093f39ebcac35c1` |

Derivation (mechanical, no value changed):

1. Join the three files in the order `locale.rs`, `plurals.rs`, `decimal.rs`.
2. Remove comment lines, attribute lines and empty lines.
3. Convert Rust constant syntax to Zig syntax: `pub(crate) const` to `pub const`,
   `&[[u8; N]]` to `[]const [N]u8` (also `u16`, and `char` to `u21`), `&[u8]`/`&[u16]`/`&[u32]`
   to `[]const T`, `crate::table::Strs { text: .., ends: &[..] }` to `Strs{ .text = .., .ends = &.{..} }`,
   and `[`/`]` to `.{`/`}` outside the `text` strings.
4. Remove unused `LIKELY_LANGUAGE_SCRIPT`, split strings longer than 100 code points with `++`,
   and format number rows to at most 100 code points (`zig fmt`). No value changed.

The kept tables are `LIKELY_LANGUAGE`, `LIKELY_LANGUAGE_REGION`, `PARENT_KEYS`, `PARENTS`,
`CARDINAL_KEYS`, `CARDINAL_SETS`, `SETS`, `RULE_ENDS`, `RULE_WORDS`, `SYMBOLS_KEYS`, `SYMBOLS_ROWS`,
`SYMBOLS_TEXT`, `SYMBOLS_GROUPING`, `DIGITS_KEYS` and `DIGITS`.
