"""Static XML/I3D checks and executable Lua dispenser regression scenarios.

Python dependencies for the executable Lua scenarios: lupa.
Usage: python tests/validate_diesel_production.py
"""
from pathlib import Path
import argparse
import sys
import xml.etree.ElementTree as ET

args_parser = argparse.ArgumentParser(description=__doc__)
args_parser.add_argument('--game-dir', type=Path, help='Optional installed FS25 directory: validate standard sections against its XSD')
args_parser.add_argument('--map-dir', type=Path, help='Optional FS25_AbandonedTaiga_4x directory: check barrel resource')
args = args_parser.parse_args()

ROOT = Path(__file__).resolve().parents[1]
DIR = ROOT / 'map/placeables/DieselProduction'
cfg = ET.parse(DIR / 'DieselProduction.xml').getroot()
model = ET.parse(DIR / 'DieselProduction.i3d').getroot()
mod = ET.parse(ROOT / 'modDesc.xml').getroot()
scene = model.find('Scene')
maps = {}
for entry in cfg.findall('i3dMappings/i3dMapping'):
    name, path = entry.get('id'), entry.get('node')
    assert name not in maps, f'Duplicate mapping {name}'
    root_index, children = path.split('>')
    assert root_index == '0', f'Functional node outside 0>: {name}'
    n = scene[int(root_index)]
    for index in children.split('|') if children else []:
        n = n[int(index)]
    maps[name] = n
for n in cfg.iter():
    if n.tag == 'i3dMapping': continue
    for attr in ('node','triggerNode','exactFillRootNode','startNode','endNode','widthNode',
                 'heightNode','aiNode','dischargeNode','linkNode','teleportNode','playerTrigger'):
        if n.get(attr) is not None:
            assert n.get(attr) in maps, f'Unresolved node {n.tag}.{attr}={n.get(attr)}'
for name in ('grainLoadTrigger','dieselRefuelTrigger','productionPlayerTrigger',
             'barrelPlayerTrigger','constructiblePalletTrigger'):
    assert maps[name].get('trigger')=='true', f'{name} must be a physics trigger'
assert int(maps['grainExactFillRoot'].get('collisionFilterGroup'),16) & 0x40000000
assert int(maps['dieselRefuelTrigger'].get('collisionFilterMask'),16) & 0x10000, 'Refuelling must detect vehicle bodies'
assert int(maps['grainLoadTrigger'].get('collisionFilterGroup'),16) & 0x20000000, 'Silo outlet must use the trigger collision group'
assert int(maps['grainLoadTrigger'].get('collisionFilterMask'),16) & 0x40000000, 'Silo outlet must detect fill roots'
assert maps['grainLoadTrigger'].get('name')=='loadingTrigger', 'Use the final silo outlet, not the prototype trigger'
assert maps['grainDischarge'].get('name')=='dischargeNode'
assert cfg.find('productionPoint/storage/bunkerFillPlane') is None, 'Closed silo has no open fill plane'
assert not any(n.get('name')=='grainLoading' for n in scene[0]), 'Obsolete helper trigger group must be removed'
spawn_places=cfg.findall('dieselProduction/barrelSpawner/spawnPlaces/spawnPlace')
assert len(spawn_places)==4, 'All four modelled barrel rows must be connected'
for i,place in enumerate(spawn_places,1):
    assert maps[place.get('startNode')].get('name')==f'barrelSpawnStart{i}'
    assert maps[place.get('endNode')].get('name')==f'barrelSpawnEnd{i}'
    assert float(place.get('maxLength'))<=1, 'Rows are one metre apart'

visual=next(n for n in scene[0] if n.get('name')=='visual')
steps=cfg.findall('constructible/stateMachine/states/state/toggleProgressMesh')
covered=[maps[n.get('node')] for n in steps]
assert len(covered)==len(set(covered))==len(visual)==24, 'All seven phases and seventeen props need exactly one owner'
assert set(covered)==set(visual), 'Construction must not leave new phases or temporary props unmanaged'
building_states=[n for n in cfg.findall('constructible/stateMachine/states/state') if n.get('class')=='ConstructibleStateBuilding']
assert len(building_states)==7
for state in building_states:
    permanent=[n for n in state.findall('toggleProgressMesh') if n.get('progressStepByStep')=='true']
    assert len(permanent)==1, state.get('name')
    for prop in state.findall('toggleProgressMesh'):
        if '_props' in prop.get('node'):
            assert prop.get('progressStepByStep') is None, 'Props must be temporary ranges'
            assert 0<=float(prop.get('progressStepMin'))<float(prop.get('progressStepMax'))<=100
ids = [n.get('nodeId') for n in scene.iter() if n.get('nodeId') is not None]
assert len(ids)==len(set(ids)), 'Duplicate I3D node IDs'
for tag in ('sourceFile','storeItem'):
    for n in mod.iter(tag):
        filename = n.get('filename') or n.get('xmlFilename')
        if filename: assert (ROOT / filename).is_file(), filename
assert any(n.get('xmlFilename')=='map/placeables/DieselProduction/DieselProduction.xml'
           for n in mod.iter('storeItem'))
assert (ROOT / cfg.findtext('base/filename')).is_file()
assert (ROOT / cfg.findtext('storeData/image')).is_file()
assert cfg.find('productionPoint/palletSpawner') is None, 'Manual barrels must not spawn automatically'
for n in cfg.findall('productionPoint/productions/production'):
    assert len(n.findall('inputs/input'))==1
    assert n.find('outputs/output').get('fillType')=='DIESEL'
required = {}
for n in cfg.findall('constructible/stateMachine/states/state/input'):
    ft = n.get('fillType')
    required[ft] = required.get(ft,0)+float(n.get('amount'))
capacities = {n.get('fillType'):float(n.get('capacity')) for n in cfg.findall('constructible/storage/capacity')}
assert all(capacities[ft]>=amount for ft,amount in required.items()), 'Construction storage must fit materials'
state_names = {n.get('name') for n in cfg.findall('constructible/stateMachine/states/state')}
for n in cfg.findall('constructible/stateMachine/transitions/transition'):
    assert n.get('from') in state_names and n.get('to') in state_names
keys = {n.get('name') for n in mod.findall('l10n/text')}
for n in cfg.iter():
    for text in list(n.attrib.values())+[n.text or '']:
        if text.startswith('$l10n_') and ('DieselProduction' in text or 'dieselProduction_' in text):
            assert text[6:] in keys, f'Missing translation {text}'
print(f'XML/I3D: {len(maps)} mappings, unique node IDs, registration, resources, recipes, construction and translations OK')

if args.game_dir:
    from lxml import etree as E
    standard = E.parse(str(DIR/'DieselProduction.xml'))
    # Custom sections are registered at runtime by the mod's specializations.
    for n in standard.xpath('//dieselProduction|//bunkerFillPlane|//toggleProgressMesh'):
        n.getparent().remove(n)
    for n in standard.xpath('//state'): n.attrib.pop('StateName',None)
    schema = E.XMLSchema(E.parse(str(args.game_dir/'shared/xml/schema/placeable.xsd')))
    schema.assertValid(standard)
    for marker in cfg.findall('triggerMarkers/triggerMarker'):
        filename=marker.get('filename')
        resolved=(args.game_dir/filename[1:]) if filename.startswith('$data/') else ROOT/filename
        assert resolved.is_file(), f'Missing marker {resolved}'
    print('Installed FS25: standard XML schema and marker resources passed')
    files={n.get('fileId'):n.get('filename') for n in model.findall('Files/File')}
    for filename in files.values():
        candidate=(args.game_dir/filename[1:]) if filename.startswith('$data/') else DIR/filename
        assert candidate.is_file() or (candidate.suffix.lower() in ('.png','.jpg') and candidate.with_suffix('.dds').is_file()), f'Missing I3D resource {candidate}'
    material_ids={n.get('materialId') for n in model.findall('Materials/Material')}
    for n in scene.iter():
        for material_id in n.get('materialIds','').split(): assert material_id in material_ids,material_id
        if n.get('referenceId') is not None: assert n.get('referenceId') in files
    for n in model.find('Materials').iter():
        for attribute in ('fileId','customShaderId'):
            if n.get(attribute) is not None: assert n.get(attribute) in files
    assert (DIR/model.find('Shapes').get('externalShapesFile')).is_file()
    for n in model.findall('UserAttributes/UserAttribute'): assert n.get('nodeId') in ids
    print('I3D: all texture/shader/reference dependencies, materials, user attributes and shapes file passed')
if args.map_dir:
    barrel_name=cfg.find('dieselProduction/barrelSpawner/pallets/pallet').get('filename')
    barrel=ET.parse(args.map_dir/barrel_name).getroot()
    fill=barrel.find('.//fillUnits/fillUnit')
    assert fill.get('fillTypes')=='DIESEL' and float(fill.get('capacity'))==600
    print('Map dependency: diesel barrel resource and 600 L capacity passed')

try:
    import lupa
except ImportError:
    # Optional local test dependency outside the repository.
    sys.path.insert(0,str(ROOT.parent / '.test-deps'))
    import lupa
lua = lupa.LuaRuntime(unpack_returned_tuples=True)
lua.execute('''
g_currentModName='FS25_AbandonedTaiga_BuildingsUnderConstruction'
Class=function(t,parent) t.__index=t; return t end
Event={new=function(mt) return setmetatable({},mt) end}
InitEventClass=function() end
FillType={DIESEL=1}
ToolType={UNDEFINED=0}
PalletSpawner={RESULT_SUCCESS=1,RESULT_NO_SPACE=0,PALLET_LIMITED_REACHED=5,RESULT_ERROR_LOADING_PALLET=2}
MathUtil={vector3Length=function(x,y,z) return math.sqrt(x*x+y*y+z*z) end}
getWorldTranslation=function(node) return node[1],node[2],node[3] end
g_i18n={getText=function(_,key) return key end}
''')
for path in ('scripts/DieselProduction/PlaceableDieselProduction.lua',
             'scripts/DieselProduction/DieselBarrelEvent.lua'):
    lua.execute((ROOT/path).read_text(encoding='utf-8'))
count = lua.execute((ROOT/'tests/diesel_production_test.lua').read_text(encoding='utf-8'))
print(f'Lua: {count} dispenser, shared capacity and client/server assertions passed')

# The bunker extension is opt-in: existing productions keep their previous
# capacity calculation while diesel grain ignores the separate fuel storage.
lua.execute('''
ProductionVisualsLifecycle={registerModule=function() end}
math.clamp=function(v,a,b) return math.max(a,math.min(v,b)) end
MathUtil.lerp=function(a,b,t) return a+(b-a)*t end
setTranslation=function(node,x,y,z) node.y=y end
setVisibility=function(node,value) node.visible=value end
''')
lua.execute((ROOT/'scripts/BunkerFillPlanes.lua').read_text(encoding='utf-8'))
lua.execute('''
local grain={capacity=10000,node={},x=0,z=0,minY=0,maxY=1,fillTypes={2,3,4}}
local legacy={node={},x=0,z=0,minY=0,maxY=1,fillTypes={2,3,4}}
local storage={capacities={[1]=25000,[2]=10000,[3]=10000,[4]=10000}}
function storage:getSupportedFillTypes() return {[1]=true,[2]=true,[3]=true,[4]=true} end
function storage:getFillLevel(ft) if ft==2 then return 5000 else return 0 end end
local placeable={bunkerFillPlanesState={storage=storage,bunkers={grain,legacy}}}
BunkerFillPlanes:updatePlaceable(placeable)
assert(math.abs(grain.node.y-0.5)<0.00001,'Explicit grain capacity must ignore diesel')
assert(math.abs(legacy.node.y-5000/27500)<0.00001,'Legacy capacity behaviour must be preserved')
placeable.spec_productionPoint={productionPoint={isFinalized=false}}
BunkerFillPlanes:updatePlaceable(placeable)
assert(not grain.node.visible and not legacy.node.visible,'Grain must be hidden during construction')
''')
print('Lua: explicit bunker capacity, legacy behaviour and construction visibility passed')

# Exercise the actual props-name matcher from ConstructibleProgressMeshes. Both
# legacy phase_01_props01 and the final model's phase01_props01 must be recognised.
import re
cpm=(ROOT/'scripts/ConstructibleProgressMeshes.lua').read_text(encoding='utf-8')
pattern=re.search(r'isConstructionProps = string.match\(nodeName, "([^"]+)"\)',cpm).group(1)
matches=lua.eval('function(name,pattern) return string.match(name,pattern) ~= nil end')
assert matches('phase_01_props01',pattern)
assert matches('phase01_props01',pattern)
assert not matches('phase01',pattern)
for n in visual:
    if '_props' in n.get('name'): assert matches(n.get('name'),pattern)
print('Lua: legacy and final-model construction props naming passed')
