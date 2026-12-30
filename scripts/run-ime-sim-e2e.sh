#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ARTIFACT_DIR="${ARTIFACT_DIR:-/tmp/typeret-ime-sim-e2e}"
HARNESS_BIN="${TYPERET_IME_HARNESS_BIN:-$ROOT_DIR/.build/debug/typeret-ime-harness}"

if [ ! -x "$HARNESS_BIN" ]; then
  echo "typeret harness binary is missing: $HARNESS_BIN" >&2
  echo "Run 'just build-harness' before this script, or use 'just e2e-sim'." >&2
  exit 2
fi

mkdir -p "$ARTIFACT_DIR"
rm -f "$ARTIFACT_DIR"/*.json "$ARTIFACT_DIR"/*.txt
export TYPERET_STATIC_DICTIONARY_PATH="${TYPERET_STATIC_DICTIONARY_PATH:-$ROOT_DIR/Resources/typeret-static-dictionary.bin}"

run_case() {
  local name="$1"
  local input="$2"
  local fake_slow="${3:-}"
  local candidate_keys="${4:-}"
  local output_json="$ARTIFACT_DIR/${name}.json"
  if [ -n "$fake_slow" ]; then
    TYPERET_FAKE_SLOW_RESULT="$fake_slow" \
      TYPERET_HARNESS_CANDIDATE_KEYS="$candidate_keys" \
      TYPERET_HARNESS_OUTPUT_PATH="$output_json" \
      "$HARNESS_BIN" "$input" \
      > "$ARTIFACT_DIR/${name}.stdout.txt" \
      2> "$ARTIFACT_DIR/${name}.stderr.txt"
  else
    TYPERET_HARNESS_CANDIDATE_KEYS="$candidate_keys" \
      TYPERET_HARNESS_OUTPUT_PATH="$output_json" \
      "$HARNESS_BIN" "$input" \
      > "$ARTIFACT_DIR/${name}.stdout.txt" \
      2> "$ARTIFACT_DIR/${name}.stderr.txt"
  fi
}

run_case raw_commit kyouhakaigigaaru
run_case slow_replacement kyouhakaigigaaru "今日は会議がある。"
run_case raw_space "feature flagwotsukau" "feature flagを使う"
run_case tab_candidate_enter kaite "LLM-SHOULD-NOT-BE-USED" "tab,down,enter"
run_case tab_candidate_esc kaite "" "tab,esc"
run_case tab_candidate_backspace kaite "" "tab,backspace"
run_case direct_f6_enter nihongo "LLM-SHOULD-NOT-BE-USED" "f6,enter"
run_case direct_f7_enter nihongo "LLM-SHOULD-NOT-BE-USED" "f7,enter"
run_case direct_f8_enter nihongo "LLM-SHOULD-NOT-BE-USED" "f8,enter"
run_case direct_f9_cycle_enter test "LLM-SHOULD-NOT-BE-USED" "f9,f9,enter"
run_case direct_f7_esc nihongo "" "f7,esc"

python3 - "$ARTIFACT_DIR" <<'PY'
import json
import sys
from pathlib import Path

artifact_dir = Path(sys.argv[1])

data = json.loads((artifact_dir / "raw_commit.json").read_text())
assert data["raw_input"] == "kyouhakaigigaaru", data
assert data["marked_text_history"][-1] == "kyouhakaigigaaru", data
assert data["slow_source"] == "none", data
assert data["commit_text"] == data["raw_input"], data

slow = json.loads((artifact_dir / "slow_replacement.json").read_text())
assert slow["slow_source"] == "fake", slow
assert slow["marked_text_history"][-2] == "kyouhakaigigaaru", slow
assert slow["marked_text_history"][-1] == "", slow
assert slow["commit_text"] == "今日は会議がある。", slow

space = json.loads((artifact_dir / "raw_space.json").read_text())
assert space["raw_input"] == "feature flagwotsukau", space
assert " " in space["marked_text_history"][-2], space
assert space["commit_text"] == "feature flagを使う", space

tab_enter = json.loads((artifact_dir / "tab_candidate_enter.json").read_text())
assert tab_enter["raw_input"] == "kaite", tab_enter
assert tab_enter["candidate_keys"] == "tab,down,enter", tab_enter
assert len(tab_enter["candidate_list"]) >= 2, tab_enter
assert "書いて" in tab_enter["candidate_list"], tab_enter
assert "ｶｲﾃ" in tab_enter["candidate_list"], tab_enter
assert "ｋａｉｔｅ" in tab_enter["candidate_list"], tab_enter
assert tab_enter["commit_text"] == tab_enter["candidate_list"][1], tab_enter
assert tab_enter["commit_text"] != "LLM-SHOULD-NOT-BE-USED", tab_enter
assert tab_enter["committed_candidates"] == [tab_enter["candidate_list"][1]], tab_enter
assert tab_enter["marked_text_history"][-3] == tab_enter["candidate_list"][0], tab_enter
assert tab_enter["marked_text_history"][-2] == tab_enter["candidate_list"][1], tab_enter
assert tab_enter["marked_text_history"][-1] == "", tab_enter
assert tab_enter["is_selecting_candidate"] is False, tab_enter

tab_esc = json.loads((artifact_dir / "tab_candidate_esc.json").read_text())
assert len(tab_esc["candidate_list"]) >= 1, tab_esc
assert tab_esc["marked_text_history"][-1] == "kaite", tab_esc
assert tab_esc["selected_candidate_history"][-1] == "", tab_esc
assert tab_esc["is_selecting_candidate"] is False, tab_esc
assert tab_esc["commit_text"] == "kaite", tab_esc

tab_backspace = json.loads((artifact_dir / "tab_candidate_backspace.json").read_text())
assert tab_backspace["marked_text_history"][-1] == "kait", tab_backspace
assert tab_backspace["selected_candidate_history"][-1] == "", tab_backspace
assert tab_backspace["is_selecting_candidate"] is False, tab_backspace
assert tab_backspace["commit_text"] == "kait", tab_backspace

direct_f6 = json.loads((artifact_dir / "direct_f6_enter.json").read_text())
assert direct_f6["marked_text_history"][-2] == "にほんご", direct_f6
assert direct_f6["commit_text"] == "にほんご", direct_f6
assert direct_f6["commit_text"] != "LLM-SHOULD-NOT-BE-USED", direct_f6

direct_f7 = json.loads((artifact_dir / "direct_f7_enter.json").read_text())
assert direct_f7["marked_text_history"][-2] == "ニホンゴ", direct_f7
assert direct_f7["commit_text"] == "ニホンゴ", direct_f7

direct_f8 = json.loads((artifact_dir / "direct_f8_enter.json").read_text())
assert direct_f8["marked_text_history"][-2] == "ﾆﾎﾝｺﾞ", direct_f8
assert direct_f8["commit_text"] == "ﾆﾎﾝｺﾞ", direct_f8

direct_f9 = json.loads((artifact_dir / "direct_f9_cycle_enter.json").read_text())
assert direct_f9["marked_text_history"][-3] == "ｔｅｓｔ", direct_f9
assert direct_f9["marked_text_history"][-2] == "ＴＥＳＴ", direct_f9
assert direct_f9["commit_text"] == "ＴＥＳＴ", direct_f9

direct_f7_esc = json.loads((artifact_dir / "direct_f7_esc.json").read_text())
assert direct_f7_esc["marked_text_history"][-2] == "ニホンゴ", direct_f7_esc
assert direct_f7_esc["marked_text_history"][-1] == "nihongo", direct_f7_esc
assert direct_f7_esc["commit_text"] == "nihongo", direct_f7_esc

print(
    f"simulation E2E passed: raw={data['commit_text']} slow={slow['commit_text']} "
    f"space={space['commit_text']} tab_enter={tab_enter['commit_text']} "
    f"tab_esc={tab_esc['commit_text']} tab_backspace={tab_backspace['commit_text']} "
    f"f6={direct_f6['commit_text']} f7={direct_f7['commit_text']} "
    f"f8={direct_f8['commit_text']} f9={direct_f9['commit_text']}"
)
PY
