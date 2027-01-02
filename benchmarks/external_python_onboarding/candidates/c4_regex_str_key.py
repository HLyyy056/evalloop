"""Spec-compliant C-regex fast-path for one-line basic strings and bare key parts."""

import re

_SAFE_BASIC_STR = re.compile(r'[^"\\\x00-\x08\x0a-\x1f\x7f]*')
_BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")


def apply(parser_mod) -> None:
    orig_basic = parser_mod.parse_basic_str
    orig_key_part = parser_mod.parse_key_part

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
