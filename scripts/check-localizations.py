"""Check the keys referenced by Swift and format argument types in each locale."""
import json
from pathlib import Path
import re

root = Path(__file__).resolve().parents[1] / "PanBar"


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Duplicate string catalog key {key!r}")
        result[key] = value
    return result


strings = json.loads(
    (root / "Resources/Localizable.xcstrings").read_text(encoding="utf-8"),
    object_pairs_hook=unique,
)["strings"]
swift = "\n".join(path.read_text(encoding="utf-8") for path in root.rglob("*.swift"))
used = set(re.findall(r'\bL\("([^"\\]+)"', swift))
# Several models have a nested Kind enum. Directory enumeration order must
# never decide which set of strings is checked for Trade.Kind.
for prefix, model, enum_name in [
    ("trade.", "Portfolio.swift", "Kind"),
    ("alert.body.", "Alert.swift", "AlertCondition"),
]:
    used.discard(prefix)
    source = (root / "Domain/Models" / model).read_text(encoding="utf-8")
    enum = re.search(rf"enum {enum_name}: String,[^{{]*\{{([^}}]+)", source)
    cases = re.findall(r"\bcase ([\w, ]+)", enum.group(1).split("var ")[0])
    used.update(prefix + item.strip() for case in cases for item in case.split(","))

for key in sorted(used):
    if key not in strings:
        raise ValueError(f"Missing key {key}")
    args = []
    for language in ("en", "zh-Hans"):
        unit = strings[key]["localizations"].get(language, {}).get("stringUnit", {})
        if not unit.get("value"):
            raise ValueError(f"Missing {language} translation for {key}")
        args.append(sorted(re.findall(r"%(?:\d+\$)?(?:\.\d+)?(ld|@|d|i|f|s)", unit["value"])))
    if args[0] != args[1]:
        raise ValueError(f"Format arguments disagree for {key}")
print(f"Checked {len(used)} referenced keys in English and Simplified Chinese.")
