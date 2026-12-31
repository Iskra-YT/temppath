// JSON configuration parsing, including "auto" discovery and platform overrides.
module temppath::config;

import std::io;
import std::io::file;
import std::encoding::json;
import std::collections::list;
import std::collections::object;
import temppath::err;
import temppath::platform;

struct LinkSpec
{
	String name;
	String value;
}

struct Config
{
	String name;
	List{LinkSpec} links;
}

fn Config new_config(Allocator allocator)
{
	Config cfg = { .name = "".copy(allocator) };
	cfg.links.init(allocator);
	return cfg;
}

fn String select_value(Object* obj, String platform_name)
{
	// Platform-keyed object: {"linux": "/usr/bin/python3", "windows": "C:\\..."}
	String? chosen = obj.get_string(platform_name);
	if (try chosen) return chosen;
	String? fallback = obj.get_string("default") ?? obj.get_string("auto");
	if (try fallback) return fallback;
	return "";
}

fn void add_or_replace(Allocator allocator, Config* cfg, String name, String value)
{
	foreach (i, spec : cfg.links)
	{
		if (spec.name == name)
		{
			cfg.links[i].value = value.copy(allocator);
			return;
		}
	}
	cfg.links.push({ .name = name.copy(allocator), .value = value.copy(allocator) });
}

fn void? collect_links(Allocator allocator, Object* links_obj, Config* cfg)
{
	if (!links_obj.is_map()) return err::INVALID_CONFIG~;
	links_obj.@each_entry(; String key, Object* value)
	{
		if (!platform::is_valid_link_name(key)) return err::INVALID_NAME~;
		if (value.is_string())
		{
			add_or_replace(allocator, cfg, key, value.s);
		}
		else if (value.is_map())
		{
			String chosen = select_value(value, platform::name());
			if (chosen.len > 0)
			{
				add_or_replace(allocator, cfg, key, chosen);
			}
		}
		else
		{
			return err::INVALID_CONFIG~;
		}
	};
}

fn Config? parse(Allocator allocator, String text)
{
	Object*? root = json::parse(allocator, text, json::JsonFlavor.JSON);
	if (catch root) return err::INVALID_CONFIG~;
	if (!root || !root.is_map()) return err::INVALID_CONFIG~;

	Config cfg = new_config(allocator);
	String? name = root.get_string("name");
	if (try name) cfg.name = name.copy(allocator);

	Object*? links_obj = root.get("links");
	if (try links_obj) collect_links(allocator, links_obj, &cfg)!;

	// Optional platform-specific overrides: "platforms": { "linux": { "links": {...} } }
	Object*? platforms_obj = root.get("platforms");
	if (try platforms_obj)
	{
		if (!platforms_obj.is_map()) return err::INVALID_CONFIG~;
		Object*? override_obj = platforms_obj.get(platform::name());
		if (try override_obj)
		{
			if (!override_obj.is_map()) return err::INVALID_CONFIG~;
			Object*? override_links = override_obj.get("links");
			if (try override_links) collect_links(allocator, override_links, &cfg)!;
		}
	}
	return cfg;
}

fn Config? load(Allocator allocator, String path)
{
	char[]? data = file::load(allocator, path);
	if (catch e = data)
	{
		if (e == io::FILE_NOT_FOUND) return err::NOT_FOUND~;
		return err::IO_ERROR~;
	}
	return parse(allocator, (String)data);
}
