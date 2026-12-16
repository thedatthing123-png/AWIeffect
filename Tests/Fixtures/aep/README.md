Real After Effects sample projects from py-aep (https://github.com/forticheprod/py-aep), MIT License,
Copyright (c) Fortiche Production. Used only as importer test fixtures.

[`camera_rigs.aep`](https://github.com/forticheprod/py-aep/blob/main/samples/models/layer/camera_rigs.aep)
exercises one-node and two-node cameras. The fixtures are bundled with the unit-test target.

[`keyframe_spatial_bezier_arc.aep`](https://github.com/forticheprod/py-aep/blob/main/samples/models/property/keyframe_spatial_bezier_arc.aep)
checks spatial motion against [positions sampled from After Effects](https://github.com/forticheprod/py-aep/blob/main/samples/models/property/value_at_time/keyframe_spatial_bezier_arc_value_at_time.json).

`aeTiming24.json` stores 240 consecutive measurements at 24 fps from each matching project in the
[py-aep valueAtTime captures](https://github.com/forticheprod/py-aep/tree/main/samples/models/property/value_at_time).
Each row is opacity in percent or X and Y in pixels, rounded to six decimal places.
The HOLD sample changes to zero on frame 1 and back to 100 on frame 96.
