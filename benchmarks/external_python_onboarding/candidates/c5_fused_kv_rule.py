"""Cumulative fast-path: regex string/key scan + fused single-key rule + array ws."""

import re

_STR = re.compile(r'[^"\\\x00-\x08\x0a-\x1f\x7f]*')
_KEY = re.compile(r"[A-Za-z0-9_-]+")
_KWS = re.compile(r"([A-Za-z0-9_-]+)[ \t]*")
_KVP = re.compile(r"([A-Za-z0-9_-]+)[ \t]*=[ \t]*")
_AWS = re.compile(r"[ \t\n]*")


def apply(p) -> None:
    ob, okp, opk, okvp, okvr = p.parse_basic_str, p.parse_key_part, p.parse_key, p.parse_key_value_pair, p.key_value_rule
    pv, sc, frozen, err = p.parse_value, p.skip_comment, p.Flags.FROZEN, p.TOMLDecodeError

    def f_str(src, pos, _m=_STR.match):
        pos += 1
        end = _m(src, pos).end()
        return (end + 1, src[pos:end]) if end < len(src) and src[end] == '"' else ob(src, pos, multiline=False)

    def f_kp(src, pos, _m=_KEY.match):
        m = _m(src, pos)
        return (m.end(), m.group()) if m is not None else okp(src, pos)

    def f_pk(src, pos, _m=_KWS.match):
        m = _m(src, pos)
        if m is not None and m.end() < len(src) and src[m.end()] != ".":
            return m.end(), (m.group(1),)
        return opk(src, pos)

    def f_kvp(src, pos, pf, nest_lvl, _m=_KVP.match):
        m = _m(src, pos)
        if m is None:
            return okvp(src, pos, pf, nest_lvl)
        pos, val = pv(src, m.end(), pf, nest_lvl)
        return pos, (m.group(1),), val

    def f_kvr(src, pos, out, hdr, pf, _m=_KVP.match):
        m = _m(src, pos)
        if m is None:
            return okvr(src, pos, out, hdr, pf)
        pos, val = pv(src, m.end(), pf, 0)
        stem = m.group(1)
        if out.flags.is_(hdr, frozen):
            raise err(f"Cannot mutate immutable namespace {hdr}", src, pos)
        try:
            nest = out.data.get_or_create_nest(hdr)
        except KeyError:
            raise err("Cannot overwrite a value", src, pos) from None
        if stem in nest:
            raise err("Cannot overwrite a value", src, pos)
        if isinstance(val, (dict, list)):
            out.flags.set(hdr + (stem,), frozen, recursive=True)
        nest[stem] = val
        return pos

    def f_aws(src, pos, _m=_AWS.match):
        while True:
            pos = _m(src, pos).end()
            if pos < len(src) and src[pos] == "#":
                pos = sc(src, pos)
            else:
                return pos

    p.parse_one_line_basic_str, p.parse_key_part, p.parse_key = f_str, f_kp, f_pk
    p.parse_key_value_pair, p.key_value_rule, p.skip_comments_and_array_ws = f_kvp, f_kvr, f_aws
