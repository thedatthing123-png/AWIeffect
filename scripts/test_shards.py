"""Disjoint XCTest selectors. Every discovered test belongs to exactly one shard.
No test is disabled to make a shard green; CI records the complete inventory.
"""
import argparse
from functools import lru_cache
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# Text and preset renders share the second effects host. Boot one simulator
# for these suites instead of reserving a Mac for a single contact sheet.
SHARDS = ['core', 'effects-a', 'effects-b', 'renders', 'ui']
EFFECT_A = {'EffectTests', 'GlowLightRemakeTests', 'ShakeBlurRemakeTests',
            'DistortTransitionRemakeTests', 'DeskCRTEffectTests', 'StylizeRetroRemakeTests',
            'EffectsPhaseOneTests', 'RenewColorEffectsTests', 'BackgroundColorRemakeTests'}
EFFECT_B = {'DataEffectTests', 'DCTEffectTests', 'DistanceEffectTests', 'Expansion50EffectTests',
            'FlowEffectTests', 'PoissonEffectTests', 'ProjectionEffectTests',
            'SegmentPixelSortTests', 'SurfaceEffectTests', 'SurfaceFinishTests',
            'TemporalAnalysisTests', 'TemporalEffectTests', 'TextGeometryEffectTests'}
RENDERS = {'ReferenceFragmentAuditTests', 'ReferenceTransitionTests', 'ExpansionRenderTests', 'ContactSheetTests', 'BackgroundExpansionTests', 'SceneFinishTests'}
TEXT = {'TextPremadeTests', 'CraftPresets33Tests', 'TextPresetLibraryTests', 'TextStudioTests',
        'TextStudioEngineTests', 'Text3DTests', 'TextTests'}
SCOPES = {
    'cat-editor': ['AnimationTimingTests', 'GIFPlaybackTests', 'GIFTimingTests', 'CatBriefPracticeTests', 'CatComparisonTests', 'CatObservationTests', 'LetterBaselineRibbonTests',
                   'MediaPickerUITests', 'SceneRecipeTests', 'PinBrowserTests', 'BrowserMediaIntakeTests',
                   'RenderPreviewTests', 'DistortTransitionRemakeTests', 'VideoDecodeTests', 'CatFieldworkTests', 'CatWorkshopTests', 'RelightStudioTests', 'Model3DSceneTests', 'Text3DTests',
                   'ShakeBlurRemakeTests', 'NestedAudioTests', 'CharacterPerformanceTests', 'CatProductionTests', 'AssistantNativeControlsTests', 'AssistantMessageUndoTests', 'ExpressionTests',
                   'ArtStudioRenewTests', 'OverlayLibraryTests', 'AuditRenderRegressionTests',
                   'CutoutArtHandoffTests', 'PartTrackerTests', 'DrawnInkRepairTests'],
    'orbit-film': ['OrbitFilmTests'],
    'preview-repairs': ['VideoEnhanceRetimingTests', 'EditorPolishUITests'],
    'native-review': ['LandmarkMorphTests', 'NestedAudioTests', 'VideoEnhanceRetimingTests',
                      'CharacterPerformanceTests', 'PreviewPerformanceTests', 'RenderPreviewTests',
                      'EditScenarioTests', 'RelightStudioTests', 'Model3DSceneTests', 'ExportTests',
                      'EffectTests', 'EditorPolishUITests', 'HomeLibraryUITests'],
    'editor-review': ['EffectTests', 'EditorPolishUITests', 'HomeLibraryUITests', 'CutoutArtHandoffTests',
                      'MobileSubjectTests', 'PartTrackerTests', 'DrawnInkRepairTests'],
    'export': ['ResponsivePreviewTests', 'ExpressionTests', 'RenderSpeedTests', 'PreviewPerformanceTests',
               'RenderPreviewTests', 'MotionBlurSceneTests', 'MemoryTests', 'ExportTests', 'LongMixTests', 'NestedAudioTests', 'EditScenarioTests', 'Model3DSceneTests'],
    'import-art': ['AEPImportTests', 'AESourceLensTests', 'RealAEPTests', 'AMImportTests', 'SourceProjectImportTests', 'PrecompMaskImportTests',
                   'DrawStudioTests', 'CutoutStudioTests', 'ArtStudioRenewTests', 'ExportTests',
                   'VideoEnhanceRetimingTests', 'EditScenarioTests', 'PreviewPerformanceTests',
                   'RenderPreviewTests', 'RelightStudioTests', 'Model3DSceneTests', 'OrbitViewportTests',
                   'NestedAudioTests', 'RenewMediaTests', 'SoundCueTests', 'EssentialRegressionTests',
                   'SpatialProjectTests', 'SpatialRepeaterTests', 'ContourMorphTests', 'RenewCanvasTests', 'OverlayLibraryTests', 'OverlayPackTests'],
    'effect-polish': ['EffectTests','ResponsivePreviewTests','GlowLightRemakeTests',
                      'DistortTransitionRemakeTests','RenewColorEffectsTests','ExportTests',
                      'InkBenchTests', 'OpticalBenchTests', 'TransitionBenchTests', 'SignalLabTests',
                      'SpatialBenchTests', 'MapBenchTests', 'ColorBenchTests', 'TypeBenchTests',
                      'CutBenchTests', 'SurfaceBenchTests', 'TextOutlineTests', 'NestedAudioTests',
                      'LightBenchTests', 'MatteBenchTests', 'SignalBenchTests',
                      'PrintBenchTests', 'WarpBenchTests', 'PreviewImageTests', 'EssentialUITests',
                      'EditScenarioTests', 'PreviewLifetimeTests', 'ContainerInteractionUITests', 'LongMixTests', 'Model3DSceneTests',
                      'ShapeContentsTests', 'RenderPreviewTests', 'OrbitViewportTests', 'EditorPolishUITests'],
    'text-premades': ['TextPremadeTests', 'TextPresetLibraryTests', 'Text3DTests', 'TextWorkspaceUITests', 'AnimationTimingTests'],
    'text-studio': ['TextStudioTests', 'TextStudioEngineTests', 'TextGraphEditorTests', 'TextTests',
                    'Text3DTests', 'TextPresetLibraryTests', 'TextWorkspaceUITests', 'RenewCanvasTests'],
    'cinematic-rig': ['DeskCRTEffectTests', 'DistortTransitionRemakeTests', 'ArtworkRigTests', 'RigAuthoringUITests',
                      'PriorityEditingTests', 'RigOverhaulTests'],
    'core-polish': ['RelightStudioTests', 'DistortTransitionRemakeTests', 'SmoothSceneTests', 'AnimationTimingTests', 'EditorPolishUITests'],
    'spatial-light': ['RelightStudioTests', 'ThreeDTests', 'EditorPolishUITests', 'Model3DSceneTests', 'Text3DTests',
                      'TextStudioEngineTests', 'DistortTransitionRemakeTests'],
    'motion-rig': ['AnimationTimingTests', 'AnimationTimingUITests', 'ArtworkRigTests', 'RigOverhaulTests',
                   'RigAuthoringUITests', 'PhysicsModelTests', 'ThreeDTests', 'PriorityEditingTests'],
    'home': ['RenewMediaTests', 'HomeLibraryUITests', 'SourceProjectImportTests', 'ExportTests'],
    'ui-remaster': ['HomeLibraryUITests', 'EditorPolishUITests', 'AnimationTimingTests',
                    'AnimationTimingUITests', 'InlineToolsUITests', 'DrawStudioTests', 'RigAuthoringUITests',
                    'TextWorkspaceUITests', 'AWIeffectUITests', 'ExportTests', 'StabilityUITests',
                    'InlineToolsTests', 'ContainerInteractionUITests', 'RelightStudioTests', 'MotionBlurSceneTests',
                    'ResponsivePreviewTests', 'EditorPolishRegressionTests', 'LayerSelectionResponseTests',
                    'ThreeDTests', 'Model3DSceneTests', 'Text3DTests', 'TimelineEditTests', 'RenewColorEffectsTests'],
    'source-import': ['AEPImportTests', 'AMImportTests', 'SourceProjectImportTests', 'EffectsPhaseOneTests',
                      'PrecompMaskImportTests', 'RenderSpeedTests', 'ExportTests', 'MotionTrailTests', 'MemoryTests'],
    'reference-controls': ['EffectTests', 'ReviewedReferenceEffectsTests', 'ReferenceFragmentAuditTests',
                           'ReferenceTransitionTests', 'ShapeContentsTests', 'RenderSpeedTests', 'MemoryTests'],
    'reference-repairs': ['EffectTests', 'ReviewedReferenceEffectsTests', 'ContainerInteractionTests', 'LayerSelectionResponseTests', 'ContainerInteractionUITests', 'EditorPolishUITests', 'ReviewedReferenceEffectsUITests'],
    'motion-blur': ['EditorPolishUITests', 'MotionBlurTests'],
    'segmentation': ['CutoutStudioTests', 'ArtStudioRenewTests', 'DrawnInkRepairTests',
                     'MobileSubjectTests', 'PromptBenchmarkTests', 'PartTrackerTests', 'CutoutArtHandoffTests'],
    'audit': ['AuditRegressionTests', 'AuditRenderRegressionTests', 'PrecompMaskImportTests',
              'EssentialRegressionTests', 'DrawStudioTests', 'VisionTests', 'VideoDecodeTests',
              'EditorPolishRegressionTests', 'EditorPolishUITests'],
    'timing': ['AnimationTimingUITests', 'GraphRemakeUITests', 'GraphRemakeTests', 'TextGraphEditorTests',
               'OverlayLibraryTests'],
    'stability': ['InlineToolsTests', 'InlineToolsUITests', 'EditorPolishUITests',
                  'StabilityUITests', 'AnimationTimingUITests', 'ResponsivePreviewTests',
                  'LayerSelectionResponseTests'],
    'authoring': ['RigOverhaulTests', 'BoneMeshTests', 'BoneAuthoringTests', 'BugBatchBTests',
                  'TextStudioTests', 'AdvancedAuthoringRenderTests', 'GraphRemakeTests', 'RigAuthoringUITests'],
}
REPAIR_CLASSES = {'InteractiveSelectionTests', 'LibraryTests', 'RenderSpeedTests', 'MemoryTests',
                  'ArtStudioRenewTests', 'Text3DTests', 'CraftPresets33Tests', 'TextPresetLibraryTests',
                  'ResponsivePreviewTests', 'LayerSelectionResponseTests', 'DistanceEffectTests',
                  'SurfaceFinishTests', 'Expansion50EffectTests', 'DCTEffectTests'}

def needs_repair_check(target, cls, method):
    if target == 'AWIeffectUITests': return True  # Previous UI runner never initialized.
    if cls in REPAIR_CLASSES: return True
    if cls == 'TextPresetSheetTests': return not method.startswith('testGeneral')
    if cls == 'EffectTests': return method == 'testEveryNumericControlIsWired' or method.startswith('testNumericControlsPart')
    if cls == 'ExpansionRenderTests':
        return method in {'testFrequencyFiltersKeepCoverageAndEmptyPixelsClean', 'testWriteRemainingFamilyReviewArtifacts'} or method.startswith('testRemainingReviewPart')
    return False

def needs_final_repair_check(target, cls, method):
    # Owner verified Z positioning on device. Keep the startup-sensitive
    # accessibility check in the full suite, as in the UI remaster scope.
    if (cls, method) == ('ContainerInteractionUITests', 'testPositionFieldSelectsPadWithoutExtraButtonsAndNumberStillEdits'): return False
    if cls in {'AMImportTests', 'AEPImportTests', 'SourceProjectImportTests', 'PrecompMaskImportTests'}: return True
    if cls == 'EditorPolishUITests' and method in {'testMissingSourceCanBeReachedInsideSceneSettings', 'testUnresolvedSourceEffectKeepsItsVisibleStackSlot'}: return True
    if cls in {'ExportTests','EffectTests','ResponsivePreviewTests','InlineToolsUITests','GlowLightRemakeTests'}: return True
    if cls == 'AWIeffectUITests': return method in {'testNewFeatureTour', 'testTourAndScreenshots'}
    if cls in {'LibraryTests','LayerSelectionResponseTests','ContainerInteractionTests','ContainerInteractionUITests'}: return True
    if cls == 'TextPresetSheetTests': return method == 'testGeneralGlow'
    if cls == 'EditorPolishUITests':
        return method in {'testHeaderHoldStartsRangeSelectionWhileTracksRemainScrollable','testTrackHoldCanLiftAndReorderUnselectedClip'}
    if cls == 'EssentialUITests': return method == 'testGroupOpensItsOwnEditorAndReturnsToParent'
    if cls == 'Expansion50EffectTests':
        return method in {'testJunctionFlaresSeeFlatCutoutCornersAndKeepEmptyInputEmpty','testDefaultsChangeRichSourceAndBlendZeroIsExact','testOldSerializedInstancesUseIdenticalParameterFallbacks'}
    return False

def editor_check(target, cls, method):
    # Run the integration suite without starting the separate model evaluation.
    return cls not in SCOPES['segmentation']

def active_shards(scope):
    if scope == 'quick': return ['quick']
    if scope in {'all', 'editor'}:
        return [shard for shard in SHARDS if any(shard_for(*test)==shard and
                (scope == 'all' or editor_check(*test)) for test in inventory())]
    if scope in {'repairs','final-repairs'}:
        predicate=needs_repair_check if scope=='repairs' else needs_final_repair_check
        return [shard for shard in SHARDS if any(predicate(*test) and shard_for(*test)==shard for test in inventory())]
    return ['scope']

@lru_cache(maxsize=1)
def inventory():
    result = []
    for target, directory in [('AWIeffectTests', 'Tests'), ('AWIeffectUITests', 'UITests')]:
        for path in sorted((ROOT / directory).glob('*.swift')):
            source = path.read_text(encoding='utf-8-sig')
            classes = list(re.finditer(r'\bclass\s+(\w+)\s*:\s*XCTestCase\b', source))
            for i, match in enumerate(classes):
                end = classes[i+1].start() if i+1 < len(classes) else len(source)
                for method in re.findall(r'\bfunc\s+(test\w+)\s*\(', source[match.end():end]):
                    result.append((target, match[1], method))
    assert result and len(set(result)) == len(result), 'Missing or duplicate test inventory'
    return result

def shard_for(target, cls, method):
    if target == 'AWIeffectUITests': return 'ui'
    if cls in TEXT or cls == 'TextPresetSheetTests': return 'effects-b'
    if cls in EFFECT_A: return 'effects-a'
    if cls in EFFECT_B or cls.endswith('BenchTests'): return 'effects-b'
    if cls == 'LongMixTests': return 'renders'
    if cls in RENDERS: return 'renders'
    return 'core'

def selectors(scope, shard):
    tests = inventory()
    if scope == 'editor':
        chosen = [test for test in tests if shard_for(*test) == shard and editor_check(*test)]
    elif scope in {'all','repairs','final-repairs'}:
        predicate=needs_repair_check if scope=='repairs' else needs_final_repair_check
        chosen = [test for test in tests if shard_for(*test) == shard and (scope=='all' or predicate(*test))]
    else:
        assert scope in SCOPES, scope
        chosen = [test for test in tests if test[1] in SCOPES[scope]]
        if scope in {'editor-review', 'native-review'}:
            # Both reviews include the affected browser and UI checks.
            focused = {
                'EffectTests': {'testContourStudyRetainsVisibleInkAtLoopReversal',
                                'testThumbnailOverridesStayOutOfTheAppliedEffect'},
                'EditorPolishUITests': {'testLUTThumbnailsUseThreeColumnsAndApplyInOneTap',
                                        'testSmoothSceneIsDirectlyOnAdjustmentAndCamera'},
                'HomeLibraryUITests': {'testCenterPlusAndImportEntryPoints'},
            }
            chosen = [test for test in chosen if test[1] not in focused or test[2] in focused[test[1]]]
            assert all({method for _, cls, method in chosen if cls == name} == wanted
                       for name, wanted in focused.items()), 'Review selection lost a test'
        if scope == 'preview-repairs':
            chosen = [test for test in chosen if test[1] == 'VideoEnhanceRetimingTests'
                      or test[2] == 'testLUTThumbnailsUseThreeColumnsAndApplyInOneTap']
        if scope == 'ui-remaster':
            # Device-confirmed control. Keep its AX-specific assertion in the full suite.
            chosen = [test for test in chosen if test[1:] != (
                'ContainerInteractionUITests', 'testPositionFieldSelectsPadWithoutExtraButtonsAndNumberStillEdits')]
        assert {test[1] for test in chosen} == set(SCOPES[scope]), 'A scoped test class disappeared'
        if scope == 'native-review':
            # Keep the entire text and optics suite on this simulator as well.
            # Only one Mac slot is needed for this review after compilation.
            covered = set(chosen)
            chosen.extend(test for test in tests if test not in covered and shard_for(*test) == 'effects-b')
    assert chosen, f'Empty test shard: {scope}/{shard}'
    return ['-only-testing:' + '/'.join(test) for test in chosen]

def check():
    tests = inventory()
    selected = [s for shard in active_shards('all') for s in selectors('all', shard)]
    assert len(selected) == len(tests) == len(set(selected)), 'Shards overlap or omit tests'
    for scope in SCOPES: selectors(scope, 'scope')
    editor = [flag for name in active_shards('editor') for flag in selectors('editor', name)]
    combined = editor + selectors('segmentation', 'scope')
    assert len(combined) == len(selected) and set(combined) == set(selected), 'Split validation overlaps or omits tests'
    repair_tests=[test for test in tests if needs_repair_check(*test)]
    repair_flags=[flag for shard in active_shards('repairs') for flag in selectors('repairs',shard)]
    assert len(repair_flags)==len(repair_tests)==len(set(repair_flags))
    final_tests=[test for test in tests if needs_final_repair_check(*test)]
    final_flags=[flag for shard in active_shards('final-repairs') for flag in selectors('final-repairs',shard)]
    assert len(final_flags)==len(final_tests)==len(set(final_flags))
    return {shard: len(selectors('all', shard)) for shard in active_shards('all')}

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--scope', default='all')
    parser.add_argument('--shard')
    parser.add_argument('--output')
    args = parser.parse_args()
    counts = check()
    if args.shard:
        flags = selectors(args.scope, args.shard)
        if args.output: Path(args.output).write_text('\n'.join(flags) + '\n')
        else: print('\n'.join(flags))
    else:
        print(json.dumps(counts, indent=2))
