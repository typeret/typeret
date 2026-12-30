#!/usr/bin/env python3
"""Build the static reading dictionary bundled with typeret.

The input data comes from the Mozc OSS dictionary repository (BSD-3-Clause,
plus the NAIST / ICOT / public-domain notices in the upstream LICENSE file):
  - dictionary00..09.txt (main word dictionary, filtered via id.def to drop
    unnatural non-standalone verb/adjective stem fragments)
  - aux_dictionary.tsv (auxiliary cost overrides/entries)
  - dictionary_manual/{words.tsv,places.tsv,domain.txt} (manual patch entries)
  - reading_correction.tsv (common misreading corrections)
  - single_kanji.tsv (full single-kanji readings)
  - symbol/{symbol.tsv,categorized.tsv,ordering_rule.txt} (symbols)
  - emoji/{emoji_data.tsv,manual_emoji_data.tsv} (Unicode emoji)
  - emoticon/{emoticon.tsv,categorized.tsv} (kaomoji / emoticons)

The generated binary is sorted and memory-mappable so the Swift IME core and
Rust gateway can binary-search readings directly without runtime text parsing.

Binary format (little endian):
  Header (32 bytes)
    magic            8 bytes  b"TRDICT01"
    version          u32      1
    keyCount         u32
    offsetsOffset    u64      32
    recordsOffset    u64      32 + 4 * keyCount
  Offset table
    keyCount x u32: byte offset of each record relative to recordsOffset
  Records (sorted by reading UTF-8 bytes)
    keyLength        u16
    key              keyLength UTF-8 bytes
    candidateCount   u8       (max 255)
    candidateCount x:
      surfaceLength  u16
      surface        surfaceLength UTF-8 bytes
"""

from __future__ import annotations

import argparse
import collections
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT = ROOT / "Resources/typeret-static-dictionary.bin"
DEFAULT_DOWNLOAD_DIR = ROOT / "build/mozc-dictionary"
DEFAULT_COMMIT = "849994351a2f420191d147ae61ddd97b573c6c0b"
DICTIONARY_FILES = tuple(f"dictionary{i:02d}.txt" for i in range(10))
MAX_RECORD_CANDIDATES = 255
DEFAULT_COMMON_COST_THRESHOLD = 6500
DEFAULT_MANUAL_COST = 4500
DEFAULT_READING_CORRECTION_COST = 5000
DEFAULT_SYMBOL_PRIMARY_LEAD = 6
DEFAULT_EMOTICON_PRIMARY_LEAD = 6

RAW_BASE = "https://raw.githubusercontent.com/google/mozc/{commit}/{path}"
REMOTE_PATHS = {
    **{
        name: f"src/data/dictionary_oss/{name}"
        for name in DICTIONARY_FILES
    },
    "id.def": "src/data/dictionary_oss/id.def",
    "aux_dictionary.tsv": "src/data/dictionary_oss/aux_dictionary.tsv",
    "reading_correction.tsv": "src/data/dictionary_oss/reading_correction.tsv",
    "manual_words.tsv": "src/data/dictionary_manual/words.tsv",
    "manual_places.tsv": "src/data/dictionary_manual/places.tsv",
    "manual_domain.txt": "src/data/dictionary_manual/domain.txt",
    "single_kanji.tsv": "src/data/single_kanji/single_kanji.tsv",
    "symbol.tsv": "src/data/symbol/symbol.tsv",
    "symbol_categorized.tsv": "src/data/symbol/categorized.tsv",
    "symbol_ordering_rule.txt": "src/data/symbol/ordering_rule.txt",
    "emoji_data.tsv": "src/data/emoji/emoji_data.tsv",
    "manual_emoji_data.tsv": "src/data/emoji/manual_emoji_data.tsv",
    "emoticon.tsv": "src/data/emoticon/emoticon.tsv",
    "emoticon_categorized.tsv": "src/data/emoticon/categorized.tsv",
    "LICENSE": "LICENSE",
}

OPTIONAL_DOWNLOAD_FILES = tuple(
    name for name in REMOTE_PATHS if name not in DICTIONARY_FILES and name != "LICENSE"
)

# Non-standalone verb/adjective/auxiliary conjugation forms in Mozc's id.def
# that create broken fragment candidates (e.g. 侍しょ/辞しょ/知ん/終わ/高かろ).
# Usable conjugation stems needed by Swift prefixFallbackCandidates
# (連用形, 連用タ接続, 五段未然形, etc.) are intentionally preserved.
EXCLUDED_STEM_CFORMS = frozenset({
    "未然ウ接続",
    "未然特殊",
    "未然レル接続",
    "未然ヌ接続",
    "体言接続特殊",
    "体言接続特殊２",
    "仮定縮約１",
    "仮定縮約２",
    "連用ゴザイ接続",
    "ガル接続",
    "口語基本形-促音便",
    "基本形-促音便",
})

# Readings whose primary Tab conversion intent is symbols/punctuation/brackets
# rather than kanji compounds.  Leading symbols appear ahead of normal words,
# while normal words (e.g. 括弧, 矢印, 記号) stay immediately reachable after
# the lead slice so both Tab selection and Rust span_repair keep access to them.
SYMBOL_PRIMARY_READINGS = frozenset({
    "かっこ",
    "まるかっこ",
    "かぎかっこ",
    "かくかっこ",
    "なみかっこ",
    "やまかっこ",
    "すみつきかっこ",
    "こうかっこ",
    "つめかっこ",
    "にじゅうかぎかっこ",
    "やじるし",
    "きごう",
    "けいせん",
    "ずけい",
    "おんぷ",
    "はーと",
    "はてな",
    "びっくり",
    "さんてん",
    "さんてんりーだー",
    "なかぐろ",
    "なかてん",
    "とうてん",
    "くてん",
    "ぎもんふ",
    "かんたんふ",
    "だくてん",
    "はんだくてん",
    "ちょうおん",
    "いこーる",
    "ぷらす",
    "まいなす",
    "ぱーせんと",
    "ぱーみる",
    "あすたりすく",
    "あすてりすく",
    "しゃーぷ",
    "ふらっと",
    "ころん",
    "せみころん",
    "かんま",
    "こんま",
    "ぴりおど",
    "どっと",
    "すらっしゅ",
    "ばっくすらっしゅ",
    "あっとまーく",
    "あんだーばー",
    "ちるだ",
    "はいふん",
    "だっしゅ",
    "こめじるし",
    "ばつ",
    "ちぇっく",
    "すぺーど",
    "だいや",
    "くらぶ",
    "くろーばー",
    "すうがく",
    "たんい",
    "つうか",
    "ぎりしゃ",
    "きりる",
    "ろーま",
    "とらんぷ",
    "まーじゃん",
    "まーじゃんぱい",
    "ゆうびん",
    "ゆーびん",
})

EMOTICON_PRIMARY_READINGS = frozenset({
    "かおもじ",
})


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def download_file(url: str, destination: Path, *, force: bool = False) -> None:
    if destination.is_file() and destination.stat().st_size > 0 and not force:
        return
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(destination.suffix + ".partial")
    print(f"download: {url}", file=sys.stderr)
    with urllib.request.urlopen(url, timeout=120) as response, temporary.open("wb") as handle:
        while True:
            chunk = response.read(1024 * 256)
            if not chunk:
                break
            handle.write(chunk)
    temporary.replace(destination)


def ensure_mozc_inputs(target_dir: Path, commit: str, *, force_download: bool = False) -> Path:
    all_inputs = (*DICTIONARY_FILES, *OPTIONAL_DOWNLOAD_FILES)
    missing = [name for name in all_inputs if not (target_dir / name).is_file()]
    if missing:
        for name in missing:
            remote_path = REMOTE_PATHS[name]
            download_file(
                RAW_BASE.format(commit=commit, path=remote_path),
                target_dir / name,
                force=force_download,
            )
    license_path = target_dir / "LICENSE"
    if not license_path.is_file():
        download_file(
            RAW_BASE.format(commit=commit, path=REMOTE_PATHS["LICENSE"]),
            license_path,
            force=force_download,
        )
    return target_dir


def parse_pos_id_def(source_dir: Path) -> set[int]:
    """Return Mozc POS IDs corresponding to unnatural non-standalone stems."""
    id_path = source_dir / "id.def"
    if not id_path.is_file():
        return set()
    noisy_ids: set[int] = set()
    with id_path.open(encoding="utf-8") as handle:
        for line in handle:
            parts = line.strip().split(" ", 1)
            if len(parts) != 2:
                continue
            try:
                pos_id = int(parts[0])
            except ValueError:
                continue
            fields = parts[1].split(",")
            if len(fields) < 6:
                continue
            p0, _p1, _p2, _p3, ctype, cform = fields[:6]
            if p0 not in ("動詞", "形容詞", "助動詞"):
                continue
            if (
                cform in EXCLUDED_STEM_CFORMS
                or (p0 == "形容詞" and cform == "命令ｅ")
                or (p0 == "動詞" and ctype == "サ変" and cform == "未然形")
            ):
                noisy_ids.add(pos_id)
    return noisy_ids


SYMBOL_SECTION_PRIORITY = (
    "Parenthesis",
    "Major symbols",
    "Literal symbols",
    "Math",
    "Currency",
    "Minor symbols",
    "Halfwidth",
)


def parse_symbol_ordering_rule(source_dir: Path) -> dict[str, int]:
    """Return symbol -> priority rank from Mozc's ordering_rule.txt.

    Mozc's file lists ASCII Halfwidth before Major symbols and Minor symbols
    before Math (which would put "'" ahead of "★/※" for きごう and "☒" ahead
    of "×" for ばつ).  Reordering sections so Parenthesis, Major/Literal
    symbols, and Math precede Minor symbols and Halfwidth keeps Japanese Tab
    symbol candidates natural while preserving intra-section order.
    """
    rule_path = source_dir / "symbol_ordering_rule.txt"
    if not rule_path.is_file():
        return {}
    sections: dict[str, list[str]] = collections.defaultdict(list)
    section_order: list[str] = []
    current_section = ""
    with rule_path.open(encoding="utf-8") as handle:
        for raw_line in handle:
            line = raw_line.rstrip("\r\n")
            if not line:
                continue
            # Single '#' is an actual symbol entry; longer lines starting with '#' are comments/headers.
            if line.startswith("#") and line != "#":
                header = line.lstrip("#").strip()
                if header in SYMBOL_SECTION_PRIORITY:
                    current_section = header
                    if current_section not in section_order:
                        section_order.append(current_section)
                continue
            if current_section not in section_order:
                section_order.append(current_section)
            sections[current_section].append(line)

    ordered_sections = [s for s in SYMBOL_SECTION_PRIORITY if s in sections]
    ordered_sections.extend(s for s in section_order if s not in ordered_sections)

    ranks: dict[str, int] = {}
    rank = 0
    for section in ordered_sections:
        for item in sections[section]:
            if item not in ranks:
                ranks[item] = rank
                rank += 1
    return ranks


def _symbol_sort_rank(symbol: str, ordering_ranks: dict[str, int]) -> int:
    if not ordering_ranks:
        return 0
    default_rank = len(ordering_ranks)
    if symbol in ordering_ranks:
        return ordering_ranks[symbol]
    if symbol and symbol[0] in ordering_ranks:
        return ordering_ranks[symbol[0]]
    return default_rank


def _is_punctuation_only_reading(reading: str) -> bool:
    return bool(reading) and all(not ch.isalnum() and ord(ch) < 0x3040 for ch in reading)


def is_symbol_primary_reading(reading: str) -> bool:
    return (
        reading in SYMBOL_PRIMARY_READINGS
        or reading.endswith("かっこ")
        or _is_punctuation_only_reading(reading)
    )


def parse_mozc_dictionary(
    source_dir: Path,
) -> tuple[dict[str, list[tuple[str, int, int]]], dict[str, list[str]]]:
    """Return reading -> [(surface, min_cost, first_line_order)] and single kanji list.

    Also merges Mozc auxiliary, manual patch, and reading correction entries
    when present under source_dir, and filters unnatural conjugation stem rows
    when id.def is present.
    """
    noisy_pos_ids = parse_pos_id_def(source_dir)
    grouped: dict[str, dict[str, tuple[int, int]]] = collections.defaultdict(dict)
    order = 0

    def add_entry(reading: str, surface: str, cost: int) -> None:
        nonlocal order
        if not reading or not surface:
            return
        surfaces = grouped[reading]
        existing = surfaces.get(surface)
        if existing is None or cost < existing[0]:
            surfaces[surface] = (cost, existing[1] if existing is not None else order)
        order += 1

    for name in (*DICTIONARY_FILES, "manual_domain.txt"):
        path = source_dir / name
        if not path.is_file():
            if name in DICTIONARY_FILES:
                fail(f"Mozc dictionary file is missing: {path}")
            continue
        with path.open(encoding="utf-8") as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) != 5:
                    continue
                reading, _lid_text, rid_text, cost_text, surface = parts
                if not reading or not surface:
                    continue
                try:
                    rid = int(rid_text)
                    cost = int(cost_text)
                except ValueError:
                    continue
                if rid in noisy_pos_ids:
                    continue
                add_entry(reading, surface, cost)

    # aux_dictionary.tsv: key \t value \t base_key \t base_value \t cost_offset
    aux_path = source_dir / "aux_dictionary.tsv"
    if aux_path.is_file():
        with aux_path.open(encoding="utf-8") as handle:
            for line in handle:
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 5:
                    continue
                reading, surface, base_key, base_value, offset_text = parts[:5]
                if not reading or not surface:
                    continue
                try:
                    cost_offset = int(offset_text)
                except ValueError:
                    cost_offset = 0
                base_entry = grouped.get(base_key, {}).get(base_value)
                base_cost = base_entry[0] if base_entry is not None else DEFAULT_MANUAL_COST
                add_entry(reading, surface, max(0, base_cost + cost_offset))

    # dictionary_manual/{words.tsv, places.tsv}: key \t value \t pos
    for manual_name in ("manual_words.tsv", "manual_places.tsv"):
        manual_path = source_dir / manual_name
        if not manual_path.is_file():
            continue
        with manual_path.open(encoding="utf-8") as handle:
            for line in handle:
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 2:
                    continue
                reading, surface = parts[0].strip(), parts[1].strip()
                if not reading or not surface:
                    continue
                if surface not in grouped.get(reading, ()):
                    add_entry(reading, surface, DEFAULT_MANUAL_COST)

    # reading_correction.tsv: word \t error_reading \t correct_reading
    rc_path = source_dir / "reading_correction.tsv"
    if rc_path.is_file():
        with rc_path.open(encoding="utf-8") as handle:
            for line in handle:
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 2:
                    continue
                surface, error_reading = parts[0].strip(), parts[1].strip()
                if not error_reading or not surface:
                    continue
                if surface not in grouped.get(error_reading, ()):
                    add_entry(error_reading, surface, DEFAULT_READING_CORRECTION_COST)

    ordered: dict[str, list[tuple[str, int, int]]] = {}
    for reading, surfaces in grouped.items():
        items = [(surface, cost, line_order) for surface, (cost, line_order) in surfaces.items()]
        items.sort(key=lambda item: (item[1], item[2], item[0]))
        ordered[reading] = items

    single_kanji: dict[str, list[str]] = {}
    single_path = source_dir / "single_kanji.tsv"
    if single_path.is_file():
        with single_path.open(encoding="utf-8") as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 2 or not parts[0]:
                    continue
                chars = [ch for ch in parts[1] if not ch.isspace()]
                if chars:
                    single_kanji[parts[0]] = chars
    return ordered, single_kanji


def parse_extra_dictionaries(
    source_dir: Path,
) -> tuple[dict[str, list[str]], dict[str, list[str]], dict[str, list[str]]]:
    """Parse Mozc symbol, emoji, and emoticon dictionaries when present."""
    ordering_ranks = parse_symbol_ordering_rule(source_dir)

    symbols_raw: dict[str, list[str]] = collections.defaultdict(list)
    symbols_seen: dict[str, set[str]] = collections.defaultdict(set)

    def add_symbol(reading: str, value: str) -> None:
        if not reading or not value or value in symbols_seen[reading]:
            return
        symbols_seen[reading].add(value)
        symbols_raw[reading].append(value)

    symbol_path = source_dir / "symbol.tsv"
    if symbol_path.is_file():
        with symbol_path.open(encoding="utf-8") as handle:
            for index, line in enumerate(handle):
                if index == 0 and line.startswith("POS\t"):
                    continue
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 3 or not parts[1]:
                    continue
                value = parts[1]
                for reading in parts[2].split():
                    add_symbol(reading, value)

    symbol_cat_path = source_dir / "symbol_categorized.tsv"
    if symbol_cat_path.is_file():
        with symbol_cat_path.open(encoding="utf-8") as handle:
            for line in handle:
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 3 or not parts[0]:
                    continue
                value = parts[0]
                for reading in parts[2].split():
                    add_symbol(reading, value)

    symbols: dict[str, list[str]] = {}
    for reading, values in symbols_raw.items():
        if ordering_ranks:
            # Stable sort by ordering_rule.txt preserves file order for unlisted symbols (e.g. arrows).
            symbols[reading] = sorted(
                values,
                key=lambda value: _symbol_sort_rank(value, ordering_ranks),
            )
        else:
            symbols[reading] = values

    emojis: dict[str, list[str]] = collections.defaultdict(list)
    emojis_seen: dict[str, set[str]] = collections.defaultdict(set)
    for emoji_name in ("emoji_data.tsv", "manual_emoji_data.tsv"):
        emoji_path = source_dir / emoji_name
        if not emoji_path.is_file():
            continue
        with emoji_path.open(encoding="utf-8") as handle:
            for line in handle:
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 3 or not parts[1]:
                    continue
                value = parts[1]
                for reading in parts[2].split():
                    if reading and value not in emojis_seen[reading]:
                        emojis_seen[reading].add(value)
                        emojis[reading].append(value)

    emoticons: dict[str, list[str]] = collections.defaultdict(list)
    emoticons_seen: dict[str, set[str]] = collections.defaultdict(set)

    def add_emoticon(reading: str, value: str) -> None:
        if not reading or not value or value in emoticons_seen[reading]:
            return
        emoticons_seen[reading].add(value)
        emoticons[reading].append(value)

    emoticon_path = source_dir / "emoticon.tsv"
    if emoticon_path.is_file():
        with emoticon_path.open(encoding="utf-8") as handle:
            for index, line in enumerate(handle):
                if index == 0 and "\tkeys" in line:
                    continue
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 2 or not parts[0]:
                    continue
                value = parts[0]
                add_emoticon("かおもじ", value)
                for reading in parts[1].split():
                    add_emoticon(reading, value)

    emoticon_cat_path = source_dir / "emoticon_categorized.tsv"
    if emoticon_cat_path.is_file():
        with emoticon_cat_path.open(encoding="utf-8") as handle:
            for line in handle:
                stripped = line.strip()
                if not stripped or stripped.startswith("#"):
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 3 or not parts[0]:
                    continue
                value = parts[0]
                add_emoticon("かおもじ", value)
                for reading in parts[2].split():
                    add_emoticon(reading, value)

    return symbols, dict(emojis), dict(emoticons)


def select_entries(
    readings: dict[str, list[tuple[str, int, int]]],
    single_kanji: dict[str, list[str]],
    *,
    symbols: dict[str, list[str]] | None = None,
    emojis: dict[str, list[str]] | None = None,
    emoticons: dict[str, list[str]] | None = None,
    max_cost: int | None = None,
    max_candidates: int = MAX_RECORD_CANDIDATES,
    single_kanji_extra: int | None = None,
    common_cost_threshold: int = DEFAULT_COMMON_COST_THRESHOLD,
    symbol_primary_lead: int = DEFAULT_SYMBOL_PRIMARY_LEAD,
    emoticon_primary_lead: int = DEFAULT_EMOTICON_PRIMARY_LEAD,
) -> list[tuple[str, list[str]]]:
    symbols = symbols or {}
    emojis = emojis or {}
    emoticons = emoticons or {}

    selected_keys = {
        reading
        for reading, candidates in readings.items()
        if candidates and (max_cost is None or candidates[0][1] <= max_cost)
    }
    selected_keys.update(reading for reading, chars in single_kanji.items() if chars)
    selected_keys.update(reading for reading, vals in symbols.items() if vals)
    selected_keys.update(reading for reading, vals in emojis.items() if vals)
    selected_keys.update(reading for reading, vals in emoticons.items() if vals)

    record_cap = min(
        MAX_RECORD_CANDIDATES,
        max_candidates + single_kanji_extra if single_kanji_extra is not None else MAX_RECORD_CANDIDATES,
    )

    entries: list[tuple[str, list[str]]] = []
    for reading in sorted(selected_keys, key=lambda value: value.encode("utf-8")):
        candidates: list[str] = []
        seen: set[str] = set()

        def append_candidate(surface: str, limit: int = record_cap) -> bool:
            if len(candidates) >= limit:
                return False
            if surface and surface not in seen:
                seen.add(surface)
                candidates.append(surface)
            return len(candidates) < limit

        word_items = readings.get(reading, ())[:max_candidates]
        common_words = [surface for surface, cost, _ in word_items if cost <= common_cost_threshold]
        tail_words = [surface for surface, cost, _ in word_items if cost > common_cost_threshold]
        kanji_items = single_kanji.get(reading, ())
        symbol_items = symbols.get(reading, ())
        emoji_items = emojis.get(reading, ())
        emoticon_items = emoticons.get(reading, ())

        if reading in EMOTICON_PRIMARY_READINGS and emoticon_items:
            for item in emoticon_items[:emoticon_primary_lead]:
                append_candidate(item)
            for item in common_words:
                append_candidate(item)
            for item in emoticon_items[emoticon_primary_lead:]:
                append_candidate(item)
            for item in symbol_items:
                append_candidate(item)
            for item in kanji_items:
                append_candidate(item)
            for item in tail_words:
                append_candidate(item)
            for item in emoji_items:
                append_candidate(item)
        elif is_symbol_primary_reading(reading) and symbol_items:
            for item in symbol_items[:symbol_primary_lead]:
                append_candidate(item)
            for item in common_words:
                append_candidate(item)
            for item in symbol_items[symbol_primary_lead:]:
                append_candidate(item)
            for item in kanji_items:
                append_candidate(item)
            for item in tail_words:
                append_candidate(item)
            for item in emoji_items:
                append_candidate(item)
            for item in emoticon_items:
                append_candidate(item)
        else:
            for item in common_words:
                append_candidate(item)
            for item in kanji_items:
                append_candidate(item)
            for item in symbol_items:
                append_candidate(item)
            for item in tail_words:
                append_candidate(item)
            for item in emoji_items:
                append_candidate(item)
            for item in emoticon_items:
                append_candidate(item)

        if not candidates:
            continue
        entries.append((reading, candidates))
    return entries


def encode_entries(entries: list[tuple[str, list[str]]]) -> bytes:
    records = bytearray()
    offsets: list[int] = []
    candidate_count = 0
    for reading, candidates in entries:
        if len(candidates) > MAX_RECORD_CANDIDATES:
            fail(f"Too many candidates for reading {reading!r}")
        key_bytes = reading.encode("utf-8")
        if len(key_bytes) > 0xFFFF:
            fail(f"Reading is too long: {reading!r}")
        offsets.append(len(records))
        records += len(key_bytes).to_bytes(2, "little")
        records += key_bytes
        records.append(len(candidates))
        for surface in candidates:
            surface_bytes = surface.encode("utf-8")
            if len(surface_bytes) > 0xFFFF:
                fail(f"Surface is too long for reading {reading!r}")
            records += len(surface_bytes).to_bytes(2, "little")
            records += surface_bytes
            candidate_count += 1
    if len(records) > 0xFFFFFFFF:
        fail("Encoded dictionary exceeds 4 GiB")

    header = bytearray()
    header += b"TRDICT01"
    header += (1).to_bytes(4, "little")
    header += len(entries).to_bytes(4, "little")
    offsets_offset = 32
    records_offset = offsets_offset + 4 * len(entries)
    header += offsets_offset.to_bytes(8, "little")
    header += records_offset.to_bytes(8, "little")
    assert len(header) == 32

    offset_bytes = bytearray()
    for offset in offsets:
        if offset > 0xFFFFFFFF:
            fail("Record offset exceeds u32")
        offset_bytes += offset.to_bytes(4, "little")

    print(
        f"generated: keys={len(entries)} candidates={candidate_count} "
        f"bytes={len(header) + len(offset_bytes) + len(records)}",
        file=sys.stderr,
    )
    return bytes(header + offset_bytes + records)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mozc-dir",
        type=Path,
        help="Directory containing Mozc dictionary inputs",
    )
    parser.add_argument(
        "--download",
        action="store_true",
        help="Download missing Mozc inputs into --mozc-dir (default build/mozc-dictionary)",
    )
    parser.add_argument(
        "--force-download",
        action="store_true",
        help="Re-download inputs even when they already exist",
    )
    parser.add_argument("--source-commit", default=DEFAULT_COMMIT)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument(
        "--max-cost",
        type=int,
        default=None,
        help="Optional min-cost cap per reading (default: unlimited)",
    )
    parser.add_argument(
        "--max-candidates",
        type=int,
        default=MAX_RECORD_CANDIDATES,
        help="Max normal-dictionary candidates per reading (default: 255)",
    )
    parser.add_argument(
        "--single-kanji-extra",
        type=int,
        default=None,
        help="Optional extra cap above --max-candidates (default: up to 255 total)",
    )
    args = parser.parse_args()

    source_dir = args.mozc_dir
    if source_dir is None:
        source_dir = DEFAULT_DOWNLOAD_DIR
        if not all((source_dir / name).is_file() for name in DICTIONARY_FILES):
            if not args.download:
                fail(
                    "Mozc dictionary inputs not found. Pass --mozc-dir or --download "
                    f"(expected under {source_dir})."
                )
    if args.download:
        ensure_mozc_inputs(source_dir, args.source_commit, force_download=args.force_download)
    else:
        missing = [name for name in DICTIONARY_FILES if not (source_dir / name).is_file()]
        if missing:
            fail(f"Mozc dictionary files are missing under {source_dir}: {', '.join(missing)}")

    readings, single_kanji = parse_mozc_dictionary(source_dir)
    symbols, emojis, emoticons = parse_extra_dictionaries(source_dir)
    entries = select_entries(
        readings,
        single_kanji,
        symbols=symbols,
        emojis=emojis,
        emoticons=emoticons,
        max_cost=args.max_cost,
        max_candidates=args.max_candidates,
        single_kanji_extra=args.single_kanji_extra,
    )
    payload = encode_entries(entries)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    temporary = args.output.with_suffix(args.output.suffix + ".partial")
    temporary.write_bytes(payload)
    temporary.replace(args.output)
    print(f"wrote: {args.output}")


if __name__ == "__main__":
    main()
