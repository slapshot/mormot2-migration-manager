#!/usr/bin/env python3
"""Compare two copies of a component Pascal source, allowing layout changes."""
import argparse
from itertools import zip_longest
from pathlib import Path
import re


# The component uses this subset of FPC Delphi-mode syntax. Unknown constructs
# stop the check. Comments and directives are tokens so their text stays intact.
TOKEN = re.compile(
    rb"(?P<space>[ \t\r\n]+)"
    rb"|\A\xef\xbb\xbf"
    rb"|//[^\r\n]*|\{[^{}]*\}|\(\*(?:(?!\(\*|\*\))[\s\S])*\*\)"
    rb"|(?:'(?:''|[^'\r\n])*'|\#(?:\$[0-9A-Fa-f]+|%[01]+|&[0-7]+|[0-9]+))+"
    rb"|\$[0-9A-Fa-f]+|%[01]+|&[0-7]+|[0-9]+(?:\.[0-9]+)?(?:[Ee][+-]?[0-9]+)?"
    rb"|&?[A-Za-z_][A-Za-z_0-9]*"
    rb"|:=|<=|>=|<>|><|\+=|-=|\*=|/=|\.\.\.?|\(\.|\.\)|\*\*|<<|>>|@@"
    rb"|\((?!\*)|[)\[\].,;:+*/=<>@\-]"
)


def tokens(path):
    source = path.read_bytes()
    offset = 0
    while offset < len(source):
        match = TOKEN.match(source, offset)
        if match is None:
            line = source.count(b"\n", 0, offset) + 1
            raise ValueError(f"{path}:{line}: unsupported Pascal syntax at byte {offset}")
        if match.lastgroup != "space":
            yield match.group(), offset
        offset = match.end()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("formatted", type=Path)
    args = parser.parse_args()
    try:
        for index, (before, after) in enumerate(
            zip_longest(tokens(args.original), tokens(args.formatted)), start=1
        ):
            if before is None or after is None or before[0] != after[0]:
                raise ValueError(
                    f"{args.formatted}: token {index} differs (token bytes, file offset): "
                    f"{before!r} -> {after!r}"
                )
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
