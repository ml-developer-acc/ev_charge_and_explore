"""Turn OpenStreetMap opening_hours text into a simple weekly timetable.

Handles the common forms used for cafés, restaurants and shops:
    "24/7"
    "Mo-Fr 07:00-18:00; Sa 08:00-17:00; Su off"
    "Mo,We,Fr 09:00-12:00,13:00-17:30"
    "08:00-22:00"                       (every day)
    "Fr-Sa 17:00-02:00"                 (past midnight: carries into the next day)
    "Mo-Su 10:00-16:00; PH off"         (public-holiday rules are ignored)
Anything else (months, dates, weeks, sunrise, comments, "||" fallbacks, "+" open-ended) returns None,
meaning "hours unknown", rather than guessing.

The result is a compact string for the data tiles: 7 day segments, Monday first, separated by "|".
Each segment lists minute ranges "start-end" (0-1440) separated by ","; an empty segment means closed.
Example: "420-1080|420-1080|420-1080|420-1080|420-1080|480-1020|"
"""
import re

DAYS = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su']
_TIME = r'(\d{1,2}):(\d{2})'
_RANGE = re.compile(rf'^{_TIME}\s*-\s*{_TIME}$')
_RULE_SPLIT = re.compile(r';|(?<=\d)\s*,\s*(?=(?:Mo|Tu|We|Th|Fr|Sa|Su|PH)\b)')
_DAY_TOKEN = re.compile(r'^(Mo|Tu|We|Th|Fr|Sa|Su|PH|SH)(?:\s*-\s*(Mo|Tu|We|Th|Fr|Sa|Su))?$')


def _days(spec):
    """'Mo-Fr,Su' -> [0,1,2,3,4,6]; None if it contains anything we don't understand."""
    out = []
    holiday_only = True
    for part in spec.split(','):
        m = _DAY_TOKEN.match(part.strip())
        if not m:
            return None
        if m.group(1) in ('PH', 'SH'):          # public / school holidays: not modelled, so skipped
            continue
        holiday_only = False
        a = DAYS.index(m.group(1))
        b = DAYS.index(m.group(2)) if m.group(2) else a
        i = a
        while True:                              # ranges can wrap, e.g. Fr-Mo
            out.append(i)
            if i == b:
                break
            i = (i + 1) % 7
    return 'holiday' if holiday_only else out


def _times(spec):
    """'09:00-12:00,13:00-17:30' -> [(540, 720), (780, 1050)]; 'off'/'closed' -> []; None if unknown."""
    spec = spec.strip()
    if spec in ('off', 'closed'):
        return []
    out = []
    for part in spec.split(','):
        m = _RANGE.match(part.strip())
        if not m:
            return None
        h1, m1, h2, m2 = (int(x) for x in m.groups())
        start, end = h1 * 60 + m1, h2 * 60 + m2
        if not (0 <= start <= 1440 and 0 <= end <= 2880 and m1 < 60 and m2 < 60):
            return None
        if end <= start:
            end += 1440                          # e.g. 17:00-02:00 runs past midnight
        out.append((start, end))
    return out


def parse(text):
    """Return the weekly timetable string, or None if the hours can't be understood."""
    if not text:
        return None
    text = text.strip()
    if text == '24/7':
        return '|'.join(['0-1440'] * 7)
    if any(bad in text for bad in ('"', '||', '+', 'sunrise', 'sunset', 'dawn', 'dusk', '[', 'week', 'easter')):
        return None

    week = [None] * 7                            # None = not mentioned yet
    for rule in (r.strip() for r in _RULE_SPLIT.split(text)):
        if not rule:
            continue
        # Split "Mo-Fr 07:00-18:00" into a day part and a time part.
        m = re.match(r'^([A-Za-z,\s-]+?)\s+(\d.*|off|closed)$', rule)
        if m:
            days, times = _days(m.group(1)), _times(m.group(2))
        else:
            days, times = list(range(7)), _times(rule)   # rule with no days applies every day
        if days == 'holiday':
            continue
        if days is None or times is None:
            return None
        for d in days:
            week[d] = list(times)                # later rules replace earlier ones for their days

    if all(d is None for d in week):
        return None
    # Days never mentioned are closed (OSM convention); spill past-midnight time into the next day.
    days = [[] for _ in range(7)]
    for d, ranges in enumerate(week):
        for start, end in ranges or []:
            days[d].append((start, min(end, 1440)))
            if end > 1440:
                days[(d + 1) % 7].append((0, end - 1440))
    return '|'.join(','.join(f'{a}-{b}' for a, b in sorted(day)) for day in days)


if __name__ == '__main__':
    tests = {
        '24/7': '0-1440|0-1440|0-1440|0-1440|0-1440|0-1440|0-1440',
        'Mo-Fr 07:00-18:00; Sa 08:00-17:00; Su off': '420-1080|420-1080|420-1080|420-1080|420-1080|480-1020|',
        'Mo,We,Fr 09:00-12:00,13:00-17:30': '540-720,780-1050||540-720,780-1050||540-720,780-1050||',
        '08:00-22:00': '|'.join(['480-1320'] * 7),
        'Fr-Sa 17:00-02:00': '||||1020-1440|0-120,1020-1440|0-120',
        'Mo-Su 10:00-16:00; PH off': '|'.join(['600-960'] * 7),
        'Mo-Su 09:00-17:00; Su 10:00-16:00': '|'.join(['540-1020'] * 6 + ['600-960']),
        'Mo-Sa 09:30-16:30, Su 10:00-16:00': '|'.join(['570-990'] * 6 + ['600-960']),
        'Mo-Sa,PH 10:00-17:00': '|'.join(['600-1020'] * 6 + ['']),
        'Mo-Su,PH 00:00-00:00': '|'.join(['0-1440'] * 7),
        'Mo-Sa 06:00-24:00, Su 11:00-17:00': '|'.join(['360-1440'] * 6 + ['660-1020']),
        'Jan-Mar Mo-Fr 09:00-17:00': None,
        'Mo-Fr 09:00+': None,
        '"by appointment"': None,
    }
    bad = 0
    for text, want in tests.items():
        got = parse(text)
        ok = got == want
        bad += not ok
        print(('ok  ' if ok else 'FAIL'), repr(text), '->', got, '' if ok else f'(wanted {want})')
    raise SystemExit(bad)
