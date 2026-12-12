#!/usr/bin/env python3
"""Small, stable proxies, not a cyclomatic-complexity calculator."""
import re
from pathlib import Path

sources = Path(__file__).resolve().parents[1] / 'Sources'
# Count explicit control-flow keywords and short-circuit operators outside literals.
literals = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"', re.S)
branches = re.compile(r'\b(?:if|guard|case|for|while|catch)\b|&&|\|\||\?\?|(?<=\s)\?(?=\s)')
lines = decisions = 0
print('SLOC  decisions  path')
for path in sorted(sources.rglob('*.swift')):
    source = path.read_text(encoding='utf-8')
    count = sum(bool(s.strip()) and not s.lstrip().startswith('//') for s in source.splitlines())
    n = len(branches.findall(literals.sub('', source)))
    print(f'{count:4}  {n:9}  {path.relative_to(sources)}')
    lines += count
    decisions += n
print(f'{lines:4}  {decisions:9}  total')
