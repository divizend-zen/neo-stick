"""settings.txt.fill: whatever Windows says, every setting is one that macOS and Linux know.

The places are filled by the gate of inputmeter's mods (crates/gate/src/stick/fill.rs in divizend/misc/mods). The first line that fits
counts, and `*` stands for anything.
"""
import pathlib
import re
import unittest

TEMPLATE = (pathlib.Path(__file__).resolve().parents[2] / 'stick/neo-stick/settings.txt.fill').read_text()
FACTS = {'user', 'full_name', 'language', 'keyboard', 'time_zone', 'wifi_name', 'wifi_password', 'wifi_ask'}
PLACE = re.compile(r'\{(\w+)(?::([^{}]*))?\}')


def look_up(fact, lines):
    for like, then in (line.split('=', 1) for line in lines.split('|')):
        if fact == like or like.endswith('*') and fact.startswith(like[:-1]):
            return then
    raise AssertionError(f'nothing for {fact}')


def fill(**facts):
    text = PLACE.sub(lambda m: facts.get(m[1], '') if m[2] is None else look_up(facts.get(m[1], ''), m[2]), TEMPLATE)
    return dict(line.split('=', 1) for line in text.splitlines())


def options(fact):
    return {line.split('=')[0] for name, lines in PLACE.findall(TEMPLATE) if name == fact for line in lines.split('|') if line}


class Settings(unittest.TestCase):
    def test_only_facts_the_gate_knows(self):
        self.assertEqual({name for name, _ in PLACE.findall(TEMPLATE)}, FACTS)
        self.assertNotIn('{', PLACE.sub('', TEMPLATE))

    def test_known_computers(self):
        for facts, wanted in [
            (('de-DE', '0407', 'W. Europe Standard Time'), 'de_DE.UTF-8|de|com.apple.keylayout.German|3|German|Europe/Berlin'),
            (('en-DE', '0407', 'W. Europe Standard Time'), 'en_US.UTF-8|de|com.apple.keylayout.German|3|German|Europe/Berlin'),
            (('de-CH', '0807', 'W. Europe Standard Time'), 'de_CH.UTF-8|ch|com.apple.keylayout.SwissGerman|19|Swiss German|Europe/Berlin'),
            (('de-LU', '100c', 'Romance Standard Time'), 'de_DE.UTF-8|ch|com.apple.keylayout.SwissFrench|18|Swiss French|Europe/Paris'),
            (('pl-PL', '0415', 'Unknown Time'), 'en_US.UTF-8|us|com.apple.keylayout.US|0|U.S.|Europe/Berlin'),
        ]:
            got = fill(**dict(zip(('language', 'keyboard', 'time_zone'), facts)))
            keys = ('LINUX_LANGUAGE', 'LINUX_KEYBOARD', 'MAC_KEYBOARD', 'MAC_KEYBOARD_ID', 'MAC_KEYBOARD_NAME', 'TIME_ZONE')
            self.assertEqual('|'.join(got[key] for key in keys), wanted, facts)

    def test_every_line_gives_something_usable(self):
        for name, key, shape in [('language', 'LINUX_LANGUAGE', r'[a-z]{2}_[A-Z]{2}\.UTF-8'), ('keyboard', 'LINUX_KEYBOARD', '[a-z]{2}'),
                                 ('keyboard', 'MAC_KEYBOARD', r'com\.apple\.keylayout\.\w+'), ('keyboard', 'MAC_KEYBOARD_ID', r'\d+'),
                                 ('keyboard', 'MAC_KEYBOARD_NAME', r'[A-Za-z. ]+'), ('time_zone', 'TIME_ZONE', r'\w+/\w+')]:
            for option in options(name):
                self.assertRegex(fill(**{name: option.rstrip('*')})[key], f'^{shape}$')


if __name__ == '__main__':
    unittest.main()
