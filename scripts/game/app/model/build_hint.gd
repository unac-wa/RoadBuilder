class_name BuildHint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=model_build_hint|deps=none|callers=main.gd,build_readout.gd|risk=1
#@ai:tags=model,build,hint,readout,tint,color

enum Level { NORMAL, SNAP, WARNING, ERROR }


# @AI:FN <=main.gd:_refresh_build_ghost ; <=build_readout.gd:_on_readout_changed ; hint level -> readout color
static func tint(level: int) -> Color:
	match level:
		Level.SNAP:
			return Color("5edceb")
		Level.WARNING:
			return Color("ffca53")
		Level.ERROR:
			return Color("ff6158")
	return Color("ff942e")
