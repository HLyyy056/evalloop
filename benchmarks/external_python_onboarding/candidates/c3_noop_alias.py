"""No-op candidate: wraps parse_key_part with zero algorithmic gain."""


def apply(parser_mod) -> None:
    orig_key_part = parser_mod.parse_key_part

    def passthrough_key_part(src, pos):
        return orig_key_part(src, pos)

    parser_mod.parse_key_part = passthrough_key_part
