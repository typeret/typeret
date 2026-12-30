#!/usr/bin/env python3
"""Unit and integrity tests for the bundled Mozc-derived static dictionary."""

from __future__ import annotations

import importlib.util
import io
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/generate-typeret-static-dictionary.py"
BIN_PATH = ROOT / "Resources/typeret-static-dictionary.bin"
LICENSE_PATH = ROOT / "Resources/typeret-static-dictionary.LICENSE"

_SPEC = importlib.util.spec_from_file_location("generate_static_dictionary", SCRIPT)
assert _SPEC and _SPEC.loader
mod = importlib.util.module_from_spec(_SPEC)
sys.modules["generate_static_dictionary"] = mod
_SPEC.loader.exec_module(mod)


def _write_dictionary_files(directory: Path, contents: dict[str, str]) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    for name in mod.DICTIONARY_FILES:
        (directory / name).write_text(contents.get(name, ""), encoding="utf-8")
    for extra in (
        "id.def",
        "aux_dictionary.tsv",
        "reading_correction.tsv",
        "manual_words.tsv",
        "manual_places.tsv",
        "manual_domain.txt",
        "single_kanji.tsv",
        "symbol.tsv",
        "symbol_categorized.tsv",
        "symbol_ordering_rule.txt",
        "emoji_data.tsv",
        "manual_emoji_data.tsv",
        "emoticon.tsv",
        "emoticon_categorized.tsv",
        "LICENSE",
    ):
        if extra in contents:
            (directory / extra).write_text(contents[extra], encoding="utf-8")


class StaticDictionaryGeneratorTests(unittest.TestCase):
    def test_parse_mozc_dictionary_sorts_and_keeps_first_order(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            src = Path(td)
            _write_dictionary_files(
                src,
                {
                    "dictionary00.txt": "\n".join(
                        [
                            "あいう\t1\t1\t100\t亜伊宇",
                            "あいう\t2\t2\t50\t愛意雨",
                            "あいう\t3\t3\t50\t亜伊宇",
                            "あいう\t4\t4\t20\tあいう",
                            "bad\tline",
                            "x\t1\t2\tnotint\t面",
                            "えお\t1\t1\t500\t絵尾",
                            "",
                        ]
                    ),
                    "dictionary01.txt": "かき\t1\t1\t10\t柿\n",
                    "single_kanji.tsv": "あ\t亜 唖\nか\t蚊 家\nbad\n",
                    "LICENSE": "license text",
                },
            )
            readings, single = mod.parse_mozc_dictionary(src)
            self.assertEqual(
                readings["あいう"],
                [("あいう", 20, 3), ("亜伊宇", 50, 0), ("愛意雨", 50, 1)],
            )
            self.assertEqual(readings["かき"], [("柿", 10, 5)])
            self.assertEqual(single, {"あ": ["亜", "唖"], "か": ["蚊", "家"]})

    def test_parse_mozc_dictionary_missing_file_fails(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(SystemExit):
                mod.parse_mozc_dictionary(Path(td) / "missing")

    def test_select_entries_cost_dedupe_caps_and_utf8_sort(self) -> None:
        readings = {
            "あ": [("亜", 10, 0), ("阿", 20, 1), ("亜", 30, 2), ("あ", 100, 3)],
            "い": [("伊", 600, 0)],
            "う": [("宇", 4000, 0), ("羽", 3000, 1)],
            "え": [("江", 10, 0)],
        }
        single = {"あ": ["唖", "娃", "阿"], "お": ["尾", "緒"], "え": ["絵"]}
        entries = mod.select_entries(
            readings,
            single,
            max_cost=2000,
            max_candidates=2,
            single_kanji_extra=1,
        )
        readings_only = [r for r, _ in entries]
        # UTF-8 byte sort of hiragana keys: う is excluded (min cost 3000 > max), others remain.
        self.assertEqual(
            [r for r in readings_only if r in {"あ", "い", "う", "え", "お"}],
            ["あ", "い", "え", "お"],
        )
        by_reading = {r: c for r, c in entries}
        # max_candidates=2 -> 亜, 阿; single_kanji_extra=1 -> 唖 (娃/阿 stop at limit/dedupe).
        self.assertEqual(by_reading["あ"], ["亜", "阿", "唖"])
        self.assertEqual(by_reading["え"], ["江", "絵"])
        self.assertEqual(by_reading["お"], ["尾", "緒"])
        self.assertEqual(by_reading["い"], ["伊"])
        self.assertNotIn("う", by_reading)

        # max_candidates=0 with extra=1 keeps one single-kanji candidate even without dict candidates.
        only_single = mod.select_entries(
            {"あ": [("亜", 10, 0)]},
            {"お": ["尾"]},
            max_cost=100,
            max_candidates=0,
            single_kanji_extra=1,
        )
        self.assertEqual(only_single, [("お", ["尾"])])

    def test_encode_entries_round_trip_format_and_errors(self) -> None:
        entries = [("あ", ["亜", "阿"]), ("かき", ["柿"]), ("abc", ["ABC"])]
        payload = mod.encode_entries(entries)
        self.assertEqual(payload[:8], b"TRDICT01")
        version, key_count, offsets_offset, records_offset = struct.unpack_from("<IIQQ", payload, 8)
        self.assertEqual(version, 1)
        self.assertEqual(key_count, 3)
        self.assertEqual(offsets_offset, 32)
        self.assertEqual(records_offset, 32 + 4 * key_count)
        offsets = list(struct.unpack_from(f"<{key_count}I", payload, offsets_offset))
        self.assertEqual(offsets[0], 0)
        records_start = records_offset
        decoded: list[tuple[str, list[str]]] = []
        for idx, off in enumerate(offsets):
            pos = records_start + off
            key_len = struct.unpack_from("<H", payload, pos)[0]
            pos += 2
            reading = payload[pos : pos + key_len].decode("utf-8")
            pos += key_len
            cand_count = payload[pos]
            pos += 1
            cands: list[str] = []
            for _ in range(cand_count):
                slen = struct.unpack_from("<H", payload, pos)[0]
                pos += 2
                cands.append(payload[pos : pos + slen].decode("utf-8"))
                pos += slen
            decoded.append((reading, cands))
            if idx + 1 < key_count:
                self.assertEqual(pos - records_start, offsets[idx + 1])
        self.assertEqual(decoded, entries)

        with self.assertRaises(SystemExit):
            mod.encode_entries([("a", [f"s{i}" for i in range(256)])])
        with self.assertRaises(SystemExit):
            mod.encode_entries([("x" * 70000, ["X"])])

    def test_download_file_caches_force_and_atomic_replace(self) -> None:
        class FakeResponse:
            def __init__(self, data: bytes) -> None:
                self._data = data
                self._stream = io.BytesIO(data)

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def read(self, n: int = -1) -> bytes:
                return self._stream.read(n)

        with tempfile.TemporaryDirectory() as td:
            dest = Path(td) / "nested" / "file.txt"
            dest.parent.mkdir(parents=True)
            dest.write_text("existing", encoding="utf-8")
            with mock.patch.object(mod.urllib.request, "urlopen") as urlopen:
                mod.download_file("https://example.invalid/a", dest)
                urlopen.assert_not_called()
                self.assertEqual(dest.read_text(encoding="utf-8"), "existing")

                urlopen.return_value = FakeResponse(b"hello world")
                mod.download_file("https://example.invalid/a", dest, force=True)
                urlopen.assert_called_once()
                self.assertEqual(dest.read_text(encoding="utf-8"), "hello world")
                self.assertFalse(dest.with_suffix(".txt.partial").exists())

                urlopen.reset_mock()
                dest.unlink()
                urlopen.return_value = FakeResponse(b"new data")
                mod.download_file("https://example.invalid/new", dest)
                self.assertEqual(dest.read_text(encoding="utf-8"), "new data")

    def test_parse_filters_noisy_stems_and_merges_manual_aux_and_corrections(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            src = Path(td)
            _write_dictionary_files(
                src,
                {
                    "id.def": "\n".join(
                        [
                            "623 動詞,自立,*,*,サ変,未然ウ接続,*",
                            "625 動詞,自立,*,*,サ変,未然形,*",
                            "726 動詞,自立,*,*,五段・カ行イ音便,連用タ接続,*",
                            "840 動詞,自立,*,*,五段動詞,未然特殊,*",
                            "1851 名詞,一般,*,*,*,*,*",
                        ]
                    ),
                    "dictionary00.txt": "\n".join(
                        [
                            "じしょ\t623\t623\t6000\t侍しょ",
                            "じしょ\t1851\t1851\t6500\t辞書",
                            "はし\t625\t625\t3500\t派し",
                            "はし\t1851\t1851\t4000\t橋",
                            "しん\t840\t840\t3000\t知ん",
                            "かい\t726\t726\t1200\t書い",
                            "あさごはん\t1851\t1851\t5000\t朝ゴハン",
                        ]
                    ),
                    "aux_dictionary.tsv": "あさごはん\t朝ごはん\tあさごはん\t朝ゴハン\t-2\n",
                    "manual_words.tsv": "# key\tvalue\tpos\nわびさび\t侘び寂び\t名詞\n",
                    "manual_places.tsv": "# key\tvalue\tpos\nあつべつ\t厚別\t地名\n",
                    "manual_domain.txt": "@example.com\t0\t0\t8000\t@example.com\n",
                    "reading_correction.tsv": "# word\terror_reading\tcorrect_reading\n雰囲気\tふいんき\tふんいき\n",
                    "symbol.tsv": "\n".join(
                        [
                            "POS\tCHAR\tReading",
                            "記号\t〔〕\tかっこ",
                            "記号\t「」\tかっこ",
                            "記号\t（）\tかっこ",
                            "記号\t→\tやじるし",
                            "記号\t←\tやじるし",
                            "記号\t×\tばつ",
                            "記号\t☒\tばつ",
                        ]
                    ),
                    "symbol_ordering_rule.txt": "\n".join(
                        [
                            "# Halfwidth",
                            "'",
                            "# Parenthesis",
                            "（",
                            "「",
                            "〔",
                            "# Minor symbols",
                            "☒",
                            "# Math",
                            "×",
                        ]
                    ),
                    "emoji_data.tsv": "1F436\t🐶\tいぬ\tDOG\t犬\n",
                    "manual_emoji_data.tsv": "1F436\t🐶\tわんこ\t\t\t\n",
                    "emoticon.tsv": "\tkeys\tcategories\n(^o^)\tにこ\tSMILE\n",
                    "emoticon_categorized.tsv": "# value\tcategory\tdescription\n(•ө•)♡\tSMILE\tはーと\n",
                },
            )
            readings, single = mod.parse_mozc_dictionary(src)
            symbols, emojis, emoticons = mod.parse_extra_dictionaries(src)
            self.assertEqual([s for s, _, _ in readings["じしょ"]], ["辞書"])
            self.assertEqual([s for s, _, _ in readings["はし"]], ["橋"])
            self.assertNotIn("しん", readings)
            self.assertEqual([s for s, _, _ in readings["かい"]], ["書い"])
            self.assertEqual([s for s, _, _ in readings["あさごはん"]], ["朝ごはん", "朝ゴハン"])
            self.assertEqual([s for s, _, _ in readings["わびさび"]], ["侘び寂び"])
            self.assertEqual([s for s, _, _ in readings["あつべつ"]], ["厚別"])
            self.assertEqual([s for s, _, _ in readings["@example.com"]], ["@example.com"])
            self.assertEqual([s for s, _, _ in readings["ふいんき"]], ["雰囲気"])
            self.assertEqual(symbols["かっこ"], ["（）", "「」", "〔〕"])
            self.assertEqual(symbols["ばつ"], ["×", "☒"])
            self.assertEqual(emojis["いぬ"], ["🐶"])
            self.assertEqual(emojis["わんこ"], ["🐶"])
            self.assertEqual(emoticons["にこ"], ["(^o^)"])
            self.assertEqual(emoticons["かおもじ"], ["(^o^)", "(•ө•)♡"])

            entries = dict(
                mod.select_entries(
                    {"かっこ": [("括弧", 4000, 0)], "いぬ": [("犬", 3000, 0)]},
                    single,
                    symbols=symbols,
                    emojis=emojis,
                    emoticons=emoticons,
                )
            )
            self.assertEqual(entries["かっこ"], ["（）", "「」", "〔〕", "括弧"])
            self.assertEqual(entries["いぬ"], ["犬", "🐶"])
            self.assertEqual(entries["かおもじ"], ["(^o^)", "(•ө•)♡"])

    def test_ensure_mozc_inputs_downloads_missing_only(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            target = Path(td) / "mozc"
            target.mkdir()
            (target / "dictionary00.txt").write_text("existing", encoding="utf-8")
            (target / "LICENSE").write_text("existing", encoding="utf-8")
            # Some of the remaining dictionary files and single_kanji are missing.
            calls: list[tuple[str, Path, bool]] = []

            def fake_download(url: str, dest: Path, *, force: bool = False) -> None:
                calls.append((url, dest, force))
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_text("downloaded", encoding="utf-8")

            with mock.patch.object(mod, "download_file", side_effect=fake_download):
                returned = mod.ensure_mozc_inputs(target, "abc123", force_download=False)
            self.assertEqual(returned, target)
            downloaded_names = {d.name for _, d, _ in calls}
            self.assertNotIn("dictionary00.txt", downloaded_names)
            self.assertNotIn("LICENSE", downloaded_names)
            self.assertIn("single_kanji.tsv", downloaded_names)
            for name in mod.DICTIONARY_FILES[1:]:
                self.assertIn(name, downloaded_names)
            self.assertTrue(all("abc123" in url for url, _, _ in calls))
            self.assertTrue(all(not force for _, _, force in calls))

            calls.clear()
            with mock.patch.object(mod, "download_file", side_effect=fake_download):
                mod.ensure_mozc_inputs(target, "def456", force_download=True)
            self.assertEqual(calls, [])  # all present, force only applies to downloads actually needed

            target2 = Path(td) / "mozc2"
            calls.clear()
            with mock.patch.object(mod, "download_file", side_effect=fake_download):
                mod.ensure_mozc_inputs(target2, "def456", force_download=True)
            self.assertEqual(
                len(calls),
                len(mod.DICTIONARY_FILES) + len(mod.OPTIONAL_DOWNLOAD_FILES) + 1,
            )
            self.assertTrue(all(force for _, _, force in calls))


class CheckedInStaticDictionaryIntegrityTests(unittest.TestCase):
    def test_checked_in_binary_format_sorted_and_usable(self) -> None:
        self.assertTrue(BIN_PATH.is_file())
        payload = BIN_PATH.read_bytes()
        self.assertGreater(len(payload), 100_000)
        self.assertEqual(payload[:8], b"TRDICT01")
        version, key_count, offsets_offset, records_offset = struct.unpack_from("<IIQQ", payload, 8)
        self.assertEqual(version, 1)
        self.assertGreater(key_count, 1000)
        self.assertEqual(offsets_offset, 32)
        self.assertEqual(records_offset, 32 + 4 * key_count)
        self.assertEqual(offsets_offset + 4 * key_count, records_offset)
        offsets = struct.unpack_from(f"<{key_count}I", payload, offsets_offset)
        self.assertEqual(offsets[0], 0)
        self.assertTrue(all(offsets[i] <= offsets[i + 1] for i in range(key_count - 1)))

        keys: list[bytes] = []
        candidate_count = 0
        for idx, off in enumerate(offsets):
            pos = records_offset + off
            key_len = struct.unpack_from("<H", payload, pos)[0]
            pos += 2
            key_bytes = payload[pos : pos + key_len]
            pos += key_len
            reading = key_bytes.decode("utf-8")
            self.assertTrue(reading)
            keys.append(key_bytes)
            cand_count = payload[pos]
            pos += 1
            self.assertGreater(cand_count, 0, reading)
            surfaces: set[str] = set()
            for _ in range(cand_count):
                slen = struct.unpack_from("<H", payload, pos)[0]
                pos += 2
                surface = payload[pos : pos + slen].decode("utf-8")
                pos += slen
                self.assertTrue(surface, reading)
                self.assertNotIn("\n", surface)
                self.assertNotIn(surface, surfaces, f"duplicate surface for {reading}")
                surfaces.add(surface)
                candidate_count += 1
            if idx + 1 < key_count:
                self.assertEqual(pos - records_offset, offsets[idx + 1])
        self.assertEqual(keys, sorted(keys), "keys must be sorted by UTF-8 bytes")
        self.assertEqual(len(set(keys)), len(keys), "keys must be unique")
        self.assertGreater(candidate_count, key_count)

        def lookup(reading: str) -> list[str]:
            target = reading.encode("utf-8")
            lo, hi = 0, key_count - 1
            while lo <= hi:
                mid = (lo + hi) // 2
                if keys[mid] < target:
                    lo = mid + 1
                elif keys[mid] > target:
                    hi = mid - 1
                else:
                    pos = records_offset + offsets[mid]
                    klen = struct.unpack_from("<H", payload, pos)[0]
                    pos += 2 + klen
                    cnt = payload[pos]
                    pos += 1
                    out = []
                    for _ in range(cnt):
                        slen = struct.unpack_from("<H", payload, pos)[0]
                        pos += 2
                        out.append(payload[pos : pos + slen].decode("utf-8"))
                        pos += slen
                    return out
            return []

        # Common readings from the checked-in Mozc-derived dictionary must resolve.
        self.assertIn("あ", lookup("あ"))
        self.assertTrue(lookup("てすと"))
        kou = lookup("こう")
        for kanji in ("考", "行", "光", "広", "講"):
            self.assertIn(kanji, kou)
        kakko = lookup("かっこ")
        self.assertEqual(kakko[:3], ["（）", "「」", "【】"])
        self.assertIn("括弧", kakko)
        yajirushi = lookup("やじるし")
        self.assertEqual(yajirushi[:4], ["→", "←", "↑", "↓"])
        self.assertIn("矢印", yajirushi)
        self.assertEqual(lookup("ばつ")[0], "×")
        self.assertIn("雰囲気", lookup("ふいんき"))
        self.assertIn("侘び寂び", lookup("わびさび"))
        self.assertNotIn("侍しょ", lookup("じしょ"))
        self.assertNotIn("派し", lookup("はし"))
        self.assertTrue(lookup("かおもじ"))
        self.assertIn("🐶", lookup("いぬ"))

    def test_checked_in_license_notice(self) -> None:
        text = LICENSE_PATH.read_text(encoding="utf-8")
        self.assertIn("Google Inc.", text)
        self.assertIn("Redistribution and use in source and binary forms", text)
        self.assertIn("NAIST", text)
        self.assertIn("ICOT", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
