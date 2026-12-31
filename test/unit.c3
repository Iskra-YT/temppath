// Unit tests for pure logic in each module.
module temppath::test;

import std::io;
import std::collections::object;
import temppath::platform;
import temppath::config;
import temppath::environment;
import temppath::shell;
import temppath::symlink;

macro void @assert_catch(#expr, String msg)
{
	if (catch #expr) return;
	io::eprintfn("expected failure: %s", msg);
	assert(false);
}

fn void test_link_names() @test
{
	assert(platform::is_valid_link_name("node"), "simple name should be valid");
	assert(platform::is_valid_link_name("my-tool_1.exe"), "dotted name should be valid");
	assert(!platform::is_valid_link_name(""), "empty name should be invalid");
	assert(!platform::is_valid_link_name("."), "dot should be invalid");
	assert(!platform::is_valid_link_name(".."), "dotdot should be invalid");
	assert(!platform::is_valid_link_name("a/b"), "separator should be invalid");
	assert(!platform::is_valid_link_name("a\\b"), "backslash should be invalid");
	assert(!platform::is_valid_link_name("a:b"), "colon should be invalid");
	assert(!platform::is_valid_link_name("bad\nname"), "control char should be invalid");
}

fn void test_config_basic() @test
{
	String json_text = `{ "name": "demo", "links": { "sh": "auto", "ls": "/bin/ls" } }`;
	config::Config? cfg = config::parse(tmem, json_text);
	if (catch e = cfg) assert(false, "valid config should parse");
	assert(cfg.name == "demo", "name should be parsed");
	assert(cfg.links.size == 2, "two links expected");
	foreach (spec : cfg.links)
	{
		if (spec.name == "sh")
		{
			assert(spec.value == "auto", "auto value preserved");
		}
		else if (spec.name == "ls")
		{
			assert(spec.value == "/bin/ls", "explicit value preserved");
		}
		else
		{
			assert(false);
		}
	}
}

fn void test_config_platform_override() @test
{
	String json_text =
		`{ "links": { "py": "auto" }, "platforms": { "linux": { "links": { "py": "/usr/bin/python3" } } } }`;
	config::Config? cfg = config::parse(tmem, json_text);
	if (catch e = cfg) assert(false, "platform override config should parse");
	assert(cfg.links.size == 1, "override should replace rather than duplicate");
	String expected = platform::name() == "linux" ? "/usr/bin/python3" : "auto";
	assert(cfg.links[0].value == expected, "platform override should apply only on linux");
}

fn void test_config_invalid() @test
{
	@assert_catch(config::parse(tmem, `{ broken`), "broken JSON should fail");
	@assert_catch(config::parse(tmem, `[1, 2, 3]`), "array root should fail");
	@assert_catch(config::parse(tmem, `{ "links": { "a/b": "auto" } }`), "invalid link name should fail");
	@assert_catch(config::parse(tmem, `{ "links": { "a": 42 } }`), "non-string link spec should fail");
}

fn void test_state_roundtrip() @test
{
	environment::State state = environment::new_state(tmem);
	state.active = true;
	state.generation = 7;
	state.config_name = "my \"config\"\nline";
	state.allow_hardlinks = false;
	environment::set_link(&state, "node", "/usr/bin/node", "symlink");
	environment::set_link(&state, "py", "/usr/bin/python3", "hardlink");

	String text = environment::serialize(tmem, &state);
	environment::State parsed = environment::new_state(tmem);
	if (catch environment::parse_into(tmem, text, &parsed)) assert(false, "state JSON should parse");
	assert(parsed.active, "active should roundtrip");
	assert(parsed.generation == 7, "generation should roundtrip");
	assert(parsed.allow_hardlinks == false, "allow_hardlinks should roundtrip");
	assert(parsed.config_name == state.config_name, "escaped config name should roundtrip");
	String? py = environment::get_link(&parsed, "py");
	if (catch py) assert(false, "link should exist");
	assert(py == "/usr/bin/python3", "link target should roundtrip");
	assert(environment::get_kind(&parsed, "py") == "hardlink", "kind should roundtrip");
	environment::remove_link(&parsed, "py");
	@assert_catch(environment::get_link(&parsed, "py"), "removed link should be absent");
}

fn void test_shell_scripts() @test
{
	String root = "/tmp/example path";
	String sh = shell::posix_script(tmem, root, true, 3);
	assert(sh.contains(root), "posix script should contain root");
	assert(!sh.contains("@ROOT@") && !sh.contains("@ACTIVE@"), "placeholders should be replaced");
	assert(sh.contains("_temppath_active='true'"), "active flag should be rendered");

	String inactive = shell::posix_script(tmem, root, false, 4);
	assert(inactive.contains("_temppath_active='false'"), "inactive flag should be rendered");

	String fish = shell::fish_script(tmem, root, true, 3);
	assert(fish.contains("set -gx PATH") && !fish.contains("@ROOT@"), "fish script should be rendered");

	String ps = shell::powershell_script(tmem, root, true, 3);
	assert(ps.contains("$temppathActive = $true") && !ps.contains("@ROOT@"), "powershell script should be rendered");

	String cmd = shell::cmd_script(tmem, root, true, 3);
	assert(cmd.contains("%PATH%") && !cmd.contains("@ROOT@"), "cmd script should be rendered");
	assert(cmd.contains("FINDSTR /I /C:"), "cmd script should avoid duplicate PATH entries");
}

fn void test_targets_equal() @test
{
	assert(symlink::targets_equal("/usr/bin/node", "/usr/bin/node"), "identical targets should match");
	assert(!symlink::targets_equal("/usr/bin/node", "/usr/bin/python"), "different targets should not match");
}
