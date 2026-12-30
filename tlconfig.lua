-- For editors' Teal language servers and `tl check`; builds use tools/compile.lua. Modules resolve from types/ (global
-- environments and declarations) and from packages/acp/src.
return {
	include_dir = { "types", "packages/acp/src" },
	global_env_def = "busted",
	gen_target = "5.1",
	gen_compat = "off",
	build_dir = "dist",
}
