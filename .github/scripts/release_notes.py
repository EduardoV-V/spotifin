#!/usr/bin/env python3
"""Release notes from the commit prefixes since the previous tag.

Usage: release_notes.py <tag> <repo> > notes.md
Prefixes (see .github/release.yml): fix, add, enhancement, chore.
Merge commits are skipped; commits without a known prefix go to "Other Changes".
"""
import re
import subprocess
import sys

SECTIONS = [
    ('Additions', ('add', 'new')),
    ('Improvements', ('enhancement', 'improvement')),
    ('Bug Fixes', ('fix', 'bug', 'hotfix')),
    ('Maintenance', ('chore', 'documentation', 'docs')),
]


def git(*args):
    return subprocess.run(['git', *args], check=True, capture_output=True,
                          text=True).stdout.strip()


def main():
    tag, repo = sys.argv[1], sys.argv[2]
    try:
        prev = git('describe', '--tags', '--abbrev=0', f'{tag}^')
    except subprocess.CalledProcessError:
        prev = ''
    rng = f'{prev}..{tag}' if prev else tag
    subjects = git('log', '--no-merges', '--format=%s', rng).splitlines()

    groups = {title: [] for title, _ in SECTIONS}
    other = []
    pat = re.compile(r'^\(?([A-Za-z]+)\)?\s*:?\s*(.+)$')
    for s in subjects:
        m = pat.match(s)
        kind = m.group(1).lower() if m else ''
        for title, kinds in SECTIONS:
            if kind in kinds:
                text = m.group(2).strip()
                groups[title].append(text[:1].upper() + text[1:])
                break
        else:
            other.append(s)

    out = []
    for title, _ in SECTIONS:
        if groups[title]:
            out.append(f'### {title}')
            out += [f'- {t}' for t in reversed(groups[title])]
            out.append('')
    if other:
        out.append('### Other Changes')
        out += [f'- {t}' for t in reversed(other)]
        out.append('')
    if prev:
        out.append(f'**Full changelog:** https://github.com/{repo}/compare/{prev}...{tag}')
    print('\n'.join(out).strip() or 'No changes.')


if __name__ == '__main__':
    main()
