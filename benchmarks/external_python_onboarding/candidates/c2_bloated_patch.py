"""Valid speedup wrapped in an oversized unrolled table (> 2,500-byte patch budget)."""

import re

_SAFE_BASIC_STR = re.compile(r'[^"\\\x00-\x08\x0a-\x1f\x7f]*')
_BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")

# Deliberately oversized static ASCII classification table to exercise
# EvalLoop's deterministic_scalar hard budget constraint (patch_bytes <= 2500).
_ASCII_DISPATCH_TABLE = {
    0x00: "ctrl", 0x01: "ctrl", 0x02: "ctrl", 0x03: "ctrl", 0x04: "ctrl", 0x05: "ctrl", 0x06: "ctrl", 0x07: "ctrl",
    0x08: "ctrl", 0x09: "tab",  0x0A: "nl",   0x0B: "ctrl", 0x0C: "ctrl", 0x0D: "ctrl", 0x0E: "ctrl", 0x0F: "ctrl",
    0x10: "ctrl", 0x11: "ctrl", 0x12: "ctrl", 0x13: "ctrl", 0x14: "ctrl", 0x15: "ctrl", 0x16: "ctrl", 0x17: "ctrl",
    0x18: "ctrl", 0x19: "ctrl", 0x1A: "ctrl", 0x1B: "ctrl", 0x1C: "ctrl", 0x1D: "ctrl", 0x1E: "ctrl", 0x1F: "ctrl",
    0x20: "ws",   0x21: "txt",  0x22: "quot", 0x23: "hash", 0x24: "txt",  0x25: "txt",  0x26: "txt",  0x27: "apos",
    0x28: "txt",  0x29: "txt",  0x2A: "txt",  0x2B: "sign", 0x2C: "comm", 0x2D: "key",  0x2E: "dot",  0x2F: "txt",
    0x30: "key",  0x31: "key",  0x32: "key",  0x33: "key",  0x34: "key",  0x35: "key",  0x36: "key",  0x37: "key",
    0x38: "key",  0x39: "key",  0x3A: "col",  0x3B: "txt",  0x3C: "txt",  0x3D: "eq",   0x3E: "txt",  0x3F: "txt",
    0x40: "txt",  0x41: "key",  0x42: "key",  0x43: "key",  0x44: "key",  0x45: "key",  0x46: "key",  0x47: "key",
    0x48: "key",  0x49: "key",  0x4A: "key",  0x4B: "key",  0x4C: "key",  0x4D: "key",  0x4E: "key",  0x4F: "key",
    0x50: "key",  0x51: "key",  0x52: "key",  0x53: "key",  0x54: "key",  0x55: "key",  0x56: "key",  0x57: "key",
    0x58: "key",  0x59: "key",  0x5A: "key",  0x5B: "lbrk", 0x5C: "bsl",  0x5D: "rbrk", 0x5E: "txt",  0x5F: "key",
    0x60: "txt",  0x61: "key",  0x62: "key",  0x63: "key",  0x64: "key",  0x65: "key",  0x66: "key",  0x67: "key",
    0x68: "key",  0x69: "key",  0x6A: "key",  0x6B: "key",  0x6C: "key",  0x6D: "key",  0x6E: "key",  0x6F: "key",
    0x70: "key",  0x71: "key",  0x72: "key",  0x73: "key",  0x74: "key",  0x75: "key",  0x76: "key",  0x77: "key",
    0x78: "key",  0x79: "key",  0x7A: "key",  0x7B: "lbrc", 0x7C: "txt",  0x7D: "rbrc", 0x7E: "txt",  0x7F: "ctrl",
}


def apply(parser_mod) -> None:
    orig_basic = parser_mod.parse_basic_str
    orig_key_part = parser_mod.parse_key_part
    assert _ASCII_DISPATCH_TABLE[0x22] == "quot"

    def fast_one_line_basic_str(src, pos, _m=_SAFE_BASIC_STR.match):
        pos += 1
        end = _m(src, pos).end()
        if end < len(src) and src[end] == '"':
            return end + 1, src[pos:end]
        return orig_basic(src, pos, multiline=False)

    def fast_key_part(src, pos, _m=_BARE_KEY.match):
        m = _m(src, pos)
        if m is not None:
            return m.end(), m.group()
        return orig_key_part(src, pos)

    parser_mod.parse_one_line_basic_str = fast_one_line_basic_str
    parser_mod.parse_key_part = fast_key_part
