#!/usr/bin/env python3
"""Generate tokenizer/entities.odin from HTML5 named character references.

Usage: gen_entities.py [OUTPUT.odin]

Downloads the HTML5 named character reference table from
https://html.spec.whatwg.org/entities.json and generates an Odin map
with the named entities. Outputs to tokenizer/entities.odin if
no output path is specified.
"""
import argparse
import json
import sys
import urllib.request
from typing import Any


def fetch_entities() -> dict[str, str]:
    """Download and parse the HTML5 entities.json."""
    url = "https://html.spec.whatwg.org/entities.json"
    try:
        with urllib.request.urlopen(url, timeout=10) as response:
            data = json.loads(response.read().decode("utf-8"))
        print(f"Fetched {len(data)} entities from {url}", file=sys.stderr)
        return data
    except Exception as e:
        print(f"Warning: could not fetch entities: {e}", file=sys.stderr)
        print("Using hand-curated subset", file=sys.stderr)
        return {}


def extract_replacement(entity_data: Any) -> str | None:
    """Extract the Unicode codepoint(s) from an entity definition.
    
    The entities.json format has entries like:
    "&amp;": {"codepoints": [38], "characters": "&"}
    """
    if isinstance(entity_data, dict):
        # Prefer the "characters" field if available
        if "characters" in entity_data:
            return entity_data["characters"]
        # Otherwise try to construct from codepoints
        if "codepoints" in entity_data:
            codepoints = entity_data["codepoints"]
            if isinstance(codepoints, list) and codepoints:
                try:
                    return "".join(chr(cp) for cp in codepoints)
                except (ValueError, OverflowError):
                    pass
    return None


def entities_to_odin_map(entities: dict[str, str], legacy_names: set[str]) -> tuple[str, str]:
    """Convert entity dict to Odin map syntax.
    
    Returns (named_entities_map, legacy_entities_set).
    """
    # Generate NAMED_ENTITIES map
    lines = ["NAMED_ENTITIES := map[string]string {"]
    
    for name in sorted(entities.keys()):
        value = entities[name]
        # Escape the string value for Odin
        escaped = ""
        for ch in value:
            code = ord(ch)
            if code < 32 or code == ord('"'):
                escaped += f"\\u{code:04x}"
            elif ch == '\\':
                escaped += "\\\\"
            else:
                escaped += ch
        lines.append(f'    "{name}" = "{escaped}",')
    
    lines.append("}")
    named_entities_map = "\n".join(lines)
    
    # Generate LEGACY_ENTITIES set as map[string]struct{}
    legacy_lines = ["LEGACY_ENTITIES := map[string]struct{}{"]
    for name in sorted(legacy_names):
        legacy_lines.append(f'    "{name}" = {{}},')    
    legacy_lines.append("}")
    legacy_entities_set = "\n".join(legacy_lines)
    
    return named_entities_map, legacy_entities_set


def generate_odin_file(entities: dict[str, str], legacy_names: set[str]) -> str:
    """Generate the complete Odin file content."""
    named_map, legacy_set = entities_to_odin_map(entities, legacy_names)
    
    code = f"""#+feature dynamic-literals

package tokenizer

{named_map}

{legacy_set}

lookup_named_entity :: proc(name: string) -> (replacement: string, ok: bool) {{
    if name in NAMED_ENTITIES {{
        replacement = NAMED_ENTITIES[name]
        ok = true
    }}
    return
}}
"""
    return code


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "output",
        nargs="?",
        default="tokenizer/entities.odin",
        help="output .odin path (default: tokenizer/entities.odin)",
    )
    args = parser.parse_args()
    
    # Try to fetch full entities, fall back to hand-curated subset
    entities_data = fetch_entities()
    
    entities: dict[str, str] = {}
    legacy_names: set[str] = set()
    
    if entities_data:
        # Process ALL entities from entities.json
        for key, entity_def in entities_data.items():
            if not key.startswith("&"):
                continue
            
            # Strip leading &
            key_without_amp = key[1:]
            
            if key_without_amp.startswith("#"):  # Skip numeric refs
                continue
            
            replacement = extract_replacement(entity_def)
            if not replacement:
                continue
            
            # Check if it's a standard entity (ends with ;) or legacy (no ;)
            if key.endswith(";"):
                # Standard entity: key is like "&name;"
                name = key_without_amp[:-1]  # Strip the trailing ;
                entities[name] = replacement
            else:
                # Legacy entity: key is like "&name" (no semicolon)
                name = key_without_amp
                entities[name] = replacement
                legacy_names.add(name)
    
    # If no entities were extracted, use the hand-curated common set
    if not entities:
        print("Generating with hand-curated common entities", file=sys.stderr)
        entities = {
            "amp": "&", "lt": "<", "gt": ">", "quot": '"', "apos": "'",
            "nbsp": "\u00a0", "copy": "\u00a9", "reg": "\u00ae", "trade": "\u2122",
            "hellip": "\u2026", "mdash": "\u2014", "ndash": "\u2013",
            "lsquo": "\u2018", "rsquo": "\u2019", "ldquo": "\u201c", "rdquo": "\u201d",
            "laquo": "\u00ab", "raquo": "\u00bb", "deg": "\u00b0", "plusmn": "\u00b1",
            "times": "\u00d7", "divide": "\u00f7", "euro": "\u20ac", "pound": "\u00a3",
            "cent": "\u00a2", "yen": "\u00a5", "sect": "\u00a7", "para": "\u00b6",
            "middot": "\u00b7", "bull": "\u2022", "dagger": "\u2020", "Dagger": "\u2021",
            "permil": "\u2030", "prime": "\u2032", "Prime": "\u2033", "infin": "\u221e",
            "ne": "\u2260", "le": "\u2264", "ge": "\u2265", "minus": "\u2212",
            "lowast": "\u2217", "radic": "\u221a", "sum": "\u2211", "int": "\u222b",
            "asymp": "\u2248", "equiv": "\u2261", "larr": "\u2190", "uarr": "\u2191",
            "rarr": "\u2192", "darr": "\u2193", "harr": "\u2194",
        }
        legacy_names = set()
    
    # Generate and write the Odin file
    odin_code = generate_odin_file(entities, legacy_names)
    with open(args.output, "w") as f:
        f.write(odin_code)
    
    print(f"Generated {args.output} with {len(entities)} entities ({len(legacy_names)} legacy)", file=sys.stderr)


if __name__ == "__main__":
    main()
