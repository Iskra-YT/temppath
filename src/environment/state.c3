// Shared metadata format: <root>/.temppath/state.json
module temppath::environment;

import std::io;
import std::io::file;
import std::io::path;
import std::encoding::json;
import std::collections::object;
import temppath::err;
import temppath::platform;

const int STATE_VERSION = 1;

struct State
{
	int version;
	bool active;
	int generation;
	String config_name;
	bool allow_hardlinks;
	Object* links;
}

fn State new_state(Allocator allocator)
{
	return {
		.version = STATE_VERSION,
		.active = false,
		.generation = 0,
		.config_name = "".copy(allocator),
		.allow_hardlinks = true,
		.links = object::new_obj(allocator),
	};
}

fn String json_escape(Allocator allocator, String s)
{
	@stack_mem(1024; Allocator smem)
	{
		DString out = dstring::new_with_capacity(smem, s.len + 8);
		foreach (c : s)
		{
			switch (c)
			{
				case '\"': out.append("\\\"");
				case '\\': out.append("\\\\");
				case '\n': out.append("\\n");
				case '\r': out.append("\\r");
				case '\t': out.append("\\t");
				default:
					if (c < 32)
					{
						out.append(string::format(smem, "\\u%04x", (uint)c));
					}
					else
					{
						out.append(c);
					}
			}
		}
		return out.str_view().copy(allocator);
	};
}

fn String serialize(Allocator allocator, State* state)
{
	@stack_mem(4096; Allocator smem)
	{
		DString out = dstring::new_with_capacity(smem, 256);
		out.append("{\n");
		out.append(string::format(smem, "  \"version\": %d,\n", state.version));
		out.append(string::format(smem, "  \"active\": %s,\n", state.active ? "true" : "false"));
		out.append(string::format(smem, "  \"generation\": %d,\n", state.generation));
		out.append(string::format(smem, "  \"config_name\": \"%s\",\n", json_escape(smem, state.config_name)));
		out.append(string::format(smem, "  \"allow_hardlinks\": %s,\n", state.allow_hardlinks ? "true" : "false"));
		out.append("  \"links\": {");
		bool first = true;
		state.links.@each_entry(; String key, Object* value)
		{
			if (value.is_string())
			{
				if (!first) out.append(",");
				first = false;
				out.append(string::format(smem, "\n    \"%s\": \"%s\"", json_escape(smem, key), json_escape(smem, value.s)));
			}
			else if (value.is_map())
			{
				String? kind = value.get_string("kind");
				String? tgt = value.get_string("target");
				if (try tgt && try kind)
				{
					if (!first) out.append(",");
					first = false;
					out.append(string::format(smem, "\n    \"%s\": {\"target\": \"%s\", \"kind\": \"%s\"}",
						json_escape(smem, key), json_escape(smem, tgt), json_escape(smem, kind)));
				}
			}
		};
		if (!first) out.append("\n  ");
		out.append("}\n}\n");
		return out.str_view().copy(allocator);
	};
}

fn void? parse_into(Allocator allocator, String text, State* state)
{
	Object*? root = json::parse(allocator, text, json::JsonFlavor.JSON);
	if (catch root) return err::INVALID_CONFIG~;
	if (!root || !root.is_map()) return err::INVALID_CONFIG~;

	int? version = root.get_int("version");
	if (try version) state.version = version;
	bool? active = root.get_bool("active");
	if (try active) state.active = active;
	int? generation = root.get_int("generation");
	if (try generation) state.generation = generation;
	String? config_name = root.get_string("config_name");
	if (try config_name) state.config_name = config_name;
	bool? allow_hardlinks = root.get_bool("allow_hardlinks");
	if (try allow_hardlinks) state.allow_hardlinks = allow_hardlinks;

	Object*? links = root.get("links");
	if (try links)
	{
		if (!links.is_map()) return err::INVALID_CONFIG~;
		links.@each_entry(; String key, Object* value)
		{
			if (value.is_string())
			{
				Object* entry = object::new_obj(allocator);
				entry.set("target", value.s);
				entry.set("kind", "symlink");
				state.links.set(key, entry);
			}
			else if (value.is_map())
			{
				String? tgt = value.get_string("target");
				String? kind = value.get_string("kind");
				if (catch tgt) return err::INVALID_CONFIG~;
				if (catch kind) return err::INVALID_CONFIG~;
				if (kind != "symlink" && kind != "hardlink") return err::INVALID_CONFIG~;
				Object* entry = object::new_obj(allocator);
				entry.set("target", tgt);
				entry.set("kind", kind);
				state.links.set(key, entry);
			}
			else
			{
				return err::INVALID_CONFIG~;
			}
		};
	}
}

fn bool? exists(String path) => path::exists((Path)path);

fn State? load(Allocator allocator, String path)
{
	if (path::is_link((Path)path)) return err::INVALID_CONFIG~;
	char[]? data = file::load(allocator, path);
	if (catch e = data)
	{
		if (e == io::FILE_NOT_FOUND) return err::NOT_INITIALIZED~;
		return err::IO_ERROR~;
	}
	State state = new_state(allocator);
	if (catch parse_into(allocator, (String)data, &state)) return err::INVALID_CONFIG~;
	return state;
}

fn void? save(Allocator allocator, String path, State* state)
{
	String text = serialize(allocator, state);
	return platform::atomic_write(allocator, path, text);
}

fn String? get_link(State* state, String name)
{
	Object*? v = state.links.get(name);
	if (catch v) return err::NOT_FOUND~;
	if (v.is_string()) return v.s;
	if (!v.is_map()) return err::INVALID_CONFIG~;
	String? tgt = v.get_string("target");
	if (catch tgt) return err::INVALID_CONFIG~;
	return tgt;
}

fn String get_kind(State* state, String name)
{
	Object*? v = state.links.get(name);
	if (catch v) return "symlink";
	if (v.is_map())
	{
		String? kind = v.get_string("kind");
		if (try kind) return kind;
	}
	return "symlink";
}

fn void set_link(State* state, String name, String target, String kind)
{
	Allocator alloc = state.links.allocator ?: mem;
	Object* entry = object::new_obj(alloc);
	entry.set("target", target);
	entry.set("kind", kind);
	state.links.set(name, entry);
}

fn void remove_link(State* state, String name)
{
	(void)state.links.map.remove(name);
}
