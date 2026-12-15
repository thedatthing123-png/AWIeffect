"""Count source IDs and their dispatch paths across the project's real-file fixtures.

This is an inventory, not a screenshot comparison. Run from any directory.
Use --json for the per-file records, unknown XML properties and mode coverage.
"""
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Tests/Fixtures"


def chunks(data, start, end):
    while start+8 <= end:
        name = data[start:start+4]
        size = int.from_bytes(data[start+4:start+8], 'big')
        offset = start+8
        limit = offset+size
        if limit > end:
            raise ValueError(f"Chunk {name!r} at {start} exceeds parent")
        if name == b"LIST" and size >= 4:
            yield data[offset:offset+4], offset+4, limit, True
        else:
            yield name, offset, limit, False
        start = limit + (size & 1)


def ae_effects(data):
    """Count only sspc children of actual effect parades, excluding descriptor templates."""
    if data[:4] != b'RIFX':
        raise ValueError('Expected a RIFX AEP project')

    def walk(start, end, parade=False, depth=0):
        if depth > 128:
            raise ValueError("Unexpected nesting")
        match = None
        for kind, lo, hi, group in chunks(data, start, end):
            if kind == b'tdmn':
                match = data[lo:hi].split(b'\0', 1)[0].decode('utf8', 'replace')
            elif group:
                if parade and kind == b'sspc' and match:
                    yield match
                elif kind in (b'Fold', b'Sfdr', b'Item', b'Layr', b'tdgp'):
                    yield from walk(lo, hi, match == 'ADBE Effect Parade' and kind == b'tdgp', depth+1)
                match = None
    yield from walk(12, min(len(data), 8+int.from_bytes(data[4:8], 'big')))


def bindings():
    source = (ROOT/'App/Render/ImportedEffects.swift').read_text(encoding='utf8')
    ae = set(re.findall(r'^\s*"(.*?)": ', source.split('private static let aeDefinitions:')[1].split('\n    ]')[0], re.M))
    host = (ROOT/'App/Import/AMImporter.swift').read_text(encoding='utf8').split('let hostEffectIDs:')[1].split('\n    ]')[0]
    controls = set(re.findall(r'^\s*"([^"]+)":', host, re.M))
    extra = (ROOT/'App/Render/XMLSourceFilters.swift').read_text(encoding='utf8')
    controls.update(re.findall(r'^\s*"(com\.[^"]+)":', extra, re.M))
    controls.update(re.findall(r'fx\["id"\] == "(com\.[^"]+)"', (ROOT/'App/Import/AMImporter.swift').read_text(encoding='utf8')))
    backdrop = set(re.findall(r'"(com\.[^"]+)"', source.split('let backdropSources:')[1].split('\n    ]')[0]))
    catalog = (ROOT/'App/Render/ReferenceFragmentCatalog.swift').read_text(encoding='utf8')
    shaders = {}
    for block in re.split(r'(?:private )?static func make_', catalog)[1:]:
        ident = re.search(r'referenceBinding: (?:nil|\d+), sourceID: "([^"]+)"', block)
        if ident and 'referenceBinding: nil' not in block and ident[1] not in backdrop:
            continue
        if ident and (ident[1] == 'com.alightcreative.internal.smoothbevel' or
                      not ident[1].startswith(('com.alightcreative.internal.', 'com.alightcreative.blend.'))):
            shaders[ident[1]] = set(re.findall(r'definition: \.\w+\("([^"]+)"', block))
    assert {'ADBE Invert','ADBE Tile'} <= ae and 'com.alightcreative.effects.flame' in shaders
    assert 'com.alightcreative.effects.shake2' in controls
    return ae, controls, shaders


def inventory():
    ae, host, shaders = bindings()
    files = {}
    unmatched = Counter()
    totals = defaultdict(Counter)
    for file in sorted(FIXTURES.rglob('*')):
        count = Counter()
        if file.suffix == '.aep':
            for match in ae_effects(file.read_bytes()):
                group = 'AE renderer' if match in ae else 'AE unresolved'
                count[match] += 1
                totals[group][match] += 1
        elif file.suffix == '.xml':
            for fx in ET.parse(file).iter('effect'):
                name = fx.get('id', '')
                if name in shaders:
                    group = 'XML shader'
                    for field in fx.findall('property'):
                        key = field.get('name', '')
                        components = {key+suffix for suffix in ('_hue', '_saturation', '_bias')}
                        if field.get('type') == 'vec3' and components <= shaders[name]:
                            continue
                        if key not in shaders[name]:
                            unmatched[name+'/'+key] += 1
                else:
                    group = 'XML host control' if name in host else 'XML unresolved'
                totals[group][name] += 1
                count[name] += 1
        else:
            continue
        files[file.relative_to(FIXTURES).as_posix()] = count
    return {'files': files, 'routes': totals, 'unmapped_shader_fields': unmatched}


if __name__ == '__main__':
    report = inventory()
    if '--json' in sys.argv:
        print(json.dumps(report, sort_keys=True, indent=2))
    else:
        for route, ids in sorted(report['routes'].items()):
            print(route, len(ids), 'IDs,', sum(ids.values()), 'slots')
            if route.endswith('unresolved'):
                print('  ', ids.most_common(12))
        print('XML shader fields without a matching control:', report['unmapped_shader_fields'].most_common(12))
