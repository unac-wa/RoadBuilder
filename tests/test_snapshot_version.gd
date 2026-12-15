extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=snapshot_version_selftest|deps=session_snapshot.gd,road_state.gd,network_fixture.gd|callers=none|risk=2
#@ai:tags=test,save,version,migrate,roundtrip
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:CONSTRAINT public api only: no private field is read here
# @AI:FN run: godot --headless --path <project> --script res://tests/test_snapshot_version.gd

const LEGACY_VERSION := 1

var _failures := 0



# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_test_version_key()
	_test_migrate_current()
	_test_road_state_roundtrip()
	print("RESULT %s" % ("PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; a fresh snapshot stamps the current version
func _test_version_key() -> void:
	var data := SessionSnapshot.new().to_dict()
	_assert(data.has("version"), "snapshot dict carries a version key")
	_assert(int(data.get("version", -1)) == SessionSnapshot.CURRENT_VERSION, "version equals CURRENT_VERSION")


# @AI:FN <=_initialize ; legacy or current input passes through, input never mutated
# @AI:WHY a forged newer version is rejected by SaveSlot.read, not by migrate
func _test_migrate_current() -> void:
	var legacy := {"version": LEGACY_VERSION}
	var upgraded := SessionSnapshot.migrate(legacy, LEGACY_VERSION)
	_assert(int(legacy.get("version", -1)) == LEGACY_VERSION, "migrate never mutates its input")
	_assert(int(upgraded.get("version", -1)) == SessionSnapshot.CURRENT_VERSION, "migrate stamps the current version")
	var current := {"version": SessionSnapshot.CURRENT_VERSION, "probe": 7}
	var kept := SessionSnapshot.migrate(current, SessionSnapshot.CURRENT_VERSION)
	_assert(int(kept.get("version", -1)) == SessionSnapshot.CURRENT_VERSION, "current version passes through")
	_assert(int(kept.get("probe", -1)) == 7, "payload keys stay untouched")
	var forged := {"version": SessionSnapshot.CURRENT_VERSION + 1}
	var refused := SessionSnapshot.migrate(forged, SessionSnapshot.CURRENT_VERSION + 1)
	_assert(int(refused.get("version", -1)) == SessionSnapshot.CURRENT_VERSION + 1, "newer version is never rewritten")


# @AI:FN <=_initialize ; fixture -> RoadState -> dict -> RoadState keeps both counts
func _test_road_state_roundtrip() -> void:
	var fixture := NetworkFixture.cross()
	var first := RoadState.from_dict(fixture)
	_assert(not first.nodes.is_empty(), "fixture loads nodes")
	_assert(not first.edges.is_empty(), "fixture loads edges")
	var again := RoadState.from_dict(first.to_dict())
	_assert(again.nodes.size() == first.nodes.size(), "nodes survive the roundtrip")
	_assert(again.edges.size() == first.edges.size(), "edges survive the roundtrip")


# @AI:FN <=_initialize ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL %s" % label)
