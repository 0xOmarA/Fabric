// FabricTestTime: the manual clocks and time sources tests drive instead of real time (docs/TESTING.md, BB 1.1,
// CR-W13-18). Every test target and every other test-support target links it, so any test can inject the same
// clock into the code under test. The target is created before its content so the package layering lands first.
