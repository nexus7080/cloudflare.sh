#!/usr/bin/env /bin/bash

# create api token (and get account id)
# https://developers.cloudflare.com/fundamentals/api/get-started/account-owned-tokens/

# docs
# https://developers.cloudflare.com/api/resources/workers/subresources/scripts/methods/delete/
# https://developers.cloudflare.com/workers/configuration/multipart-upload-metadata/
# https://developers.cloudflare.com/workers/observability/logs/tail-workers/
# https://github.com/cloudflare/cloudflare-typescript


if [[ -z CF_BUNDLE_INSTALL ]]; then
	CF_NO_BUNDLE=1
fi

help() {
	echo "cloudflare.sh <account> workers_list"
	echo "cloudflare.sh <account> workers_delete <name>"
	echo "cloudflare.sh <account> workers_deploy <name> worker.js <kv_namespaces_pid>? <d1_id>? <durable_object_class>? <asset_dir>?"
	echo "CF_BUNDLE_INSTALL="pg" ./cloudflare.sh demo workers_deploy hello worker.js"
	echo "CF_AI_BINDING=AI ./cloudflare.sh demo workers_deploy hello worker.js"
	echo "cloudflare.sh <account> workers_secret_put <name> <key> <value>"
	echo "cloudflare.sh <account> workers_cron_put <name> '<cron>' ['<cron>' ...] (replaces all schedules)"
	echo "cloudflare.sh <account> workers_cron_list <name>"
	#echo "cloudflare.sh <account> workers_tail_list"
	echo "cloudflare.sh <account> workers_tail_start <name> (returns websocket url)"
	echo "cloudflare.sh <account> workers_tail_connect <tail_id> (console.logs are in \"logs\":..)"
	echo "cloudflare.sh <account> log <name> (equivalent to workers_tail_start+workers_tail_connect)"
	#echo "cloudflare.sh <account> workers_tail_delete <name> <tail_id>"
	echo
	echo "cloudflare.sh <account> durable_list_namespaces"
	echo "cloudflare.sh <account> durable_list <namespace_id>"
	echo
	echo "cloudflare.sh <account> kv_namespaces_list"
	echo "cloudflare.sh <account> kv_namespaces_create <name>"
	echo "cloudflare.sh <account> kv_namespaces_delete <namespace_id>"
	echo "cloudflare.sh <account> kv_namespaces_list_keys <namespace_id>"
	echo "cloudflare.sh <account> kv_namespaces_put <namespace_id> <key> <value>"
	echo "cloudflare.sh <account> kv_namespaces_get <namespace_id> <key>"
	echo "cloudflare.sh <account> kv_namespaces_del <namespace_id> <key>"
	echo
	echo "cloudflare.sh <account> d1_list"
	echo "cloudflare.sh <account> d1_create <db_name> <location?(weur,wnam,enam>"
	echo "cloudflare.sh <account> d1_delete <db_id>"
	echo "cloudflare.sh <account> d1_query <db_id> <sql>"
	echo "cloudflare.sh <account> d1_export <db_id> [output.sql]"
	# echo
	echo "cloudflare.sh <account> pages_projects"
	echo "cloudflare.sh <account> pages_projects_create <project_name/subdomain>"
	echo "cloudflare.sh <account> pages_deploy <project_name> <file_path>"
	echo
	read_config || echo "<account> is a section name in cloudflare.toml"
}

read_config() {
	local script="${BASH_SOURCE[0]}" target config
	while [[ -L "$script" ]]; do
		target=$(readlink "$script") || return 1
		if [[ $target == /* ]]; then
			script=$target
		else
			script="$(dirname "$script")/$target"
		fi
	done
	config="$(dirname "$script")/cloudflare.toml"
	if [[ ! -f $config || ! -r $config ]]; then
		echo "Cannot read $config" >&2
		return 1
	fi

	# Parse only account sections and quoted fields. Never execute config text.
	REQUESTED_ACCOUNT="${1:-}" awk '
	function fail(message) {
		print message > "/dev/stderr"
		failed = 1
		exit 1
	}
	BEGIN { wanted = ENVIRON["REQUESTED_ACCOUNT"] }
	{
		sub(/^[[:space:]]+/, "")
		sub(/[[:space:]]+$/, "")
	}
	/^($|#)/ { next }
	/^\[[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*\][[:space:]]*(#.*)?$/ {
		sub(/\].*$/, "")
		sub(/^\[[[:space:]]*/, "")
		sub(/[[:space:]]+$/, "")
		section = $0
		if (section in seen) fail("Duplicate account in cloudflare.toml at line " NR)
		seen[section] = 1
		names = names (names != "" ? ", " : "") section
		next
	}
	section != "" && /^(account_id|api_token)[[:space:]]*=[[:space:]]*("[^"[:space:]\\]+"|\047[^\047[:space:]\\]+\047)[[:space:]]*(#.*)?$/ {
		key = $0
		sub(/[[:space:]]*=.*/, "", key)
		sub(/^[^=]*=[[:space:]]*/, "")
		split($0, parts, substr($0, 1, 1))
		if ((section, key) in fields) fail("Duplicate field in cloudflare.toml at line " NR)
		fields[section, key] = parts[2]
		next
	}
	{ fail("Invalid account configuration in cloudflare.toml at line " NR) }
	END {
		if (failed) exit 1
		if (wanted == "") {
			print "<account>: " (names != "" ? names : "none configured")
		} else {
			if (!(wanted in seen)) fail("Unknown account")
			if (!((wanted, "account_id") in fields) || !((wanted, "api_token") in fields))
				fail("Missing account_id or api_token in cloudflare.toml")
			print fields[wanted, "account_id"], fields[wanted, "api_token"]
		}
	}' "$config"
}

if [[ -z $1 || $1 == --help || $1 == -h ]]; then
	help
	exit
fi

unset ACCOUNT_ID API_TOKEN
credentials=$(read_config "$1") || exit 1
read -r ACCOUNT_ID API_TOKEN <<< "$credentials"
unset credentials



# https://developers.cloudflare.com/api/resources/workers/subresources/scripts/subresources/assets/subresources/upload/methods/create/#(params)%20default%20%3E%20(param)%20account_id%20%3E%20(schema)
# https://developers.cloudflare.com/workers/static-assets/direct-upload/
# https://developers.cloudflare.com/workers/static-assets/
# https://developers.cloudflare.com/cloudflare-for-platforms/workers-for-platforms/configuration/static-assets/

function upload_asset() {
	API_TOKEN="$API_TOKEN" node --input-type=module <<EOF
import * as fs from "fs";
import * as path from "path";
import * as crypto from "crypto";
import "node:process";

const accountId = "$ACCOUNT_ID";
const filesDirectory = "$2";
const scriptName = "$1";
const API_TOKEN = process.env.API_TOKEN;


// Function to calculate the SHA-256 hash of a file and truncate to 32 characters
function calculateFileHash(filePath){
  const hash = crypto.createHash("sha256");
  const fileBuffer = fs.readFileSync(filePath);
  hash.update(fileBuffer);
  const fileHash = hash.digest("hex").slice(0, 32); // Grab the first 32 characters
  const fileSize = fileBuffer.length;
  return { fileHash, fileSize };
}

// Function to gather file metadata for all files in the directory
function gatherFileMetadata(directory) {
  const files = fs.readdirSync(directory);
  const fileMetadata = {};

  files.forEach((file) => {
    const filePath = path.join(directory, file);
    const stats = fs.statSync(filePath);

    if (stats.isDirectory()) {
      // Recursively process subdirectory
      const subMetadata = gatherFileMetadata(filePath);
      // Prepend current directory name to subdirectory file paths
      Object.entries(subMetadata).forEach(([subKey, subValue]) => {
        const fullPath = \`/\${file}\${subKey}\`;
        fileMetadata[fullPath] = subValue;
      });
    } else {
      // Only process files (not directories)
      const { fileHash, fileSize } = calculateFileHash(filePath);
      fileMetadata[\`/\${file}\`] = {
        hash: fileHash,
        size: fileSize,
      };
    }
  });

  return fileMetadata;
}

function findMatch(fileHash, fileMetadata) {
  for (let prop in fileMetadata) {
    const file = fileMetadata[prop];
    if (file.hash === fileHash) {
      return prop;
    }
  }
  throw new Error("unknown fileHash");
}

function get_mime(file) {
    const url = file.toLowerCase();
    let mime_type = 'text/html';  // default
    
    // Programming/Script Files
    if (url.endsWith('.js') || url.endsWith('.mjs')) return 'application/javascript';
    if (url.endsWith('.json')) return 'application/json';
    if (url.endsWith('.wasm')) return 'application/wasm';

    // Stylesheets
    if (url.endsWith('.css')) return 'text/css';

    // Images
    if (url.endsWith('.png')) return 'image/png';
    if (url.endsWith('.jpg') || url.endsWith('.jpeg')) return 'image/jpeg';
    if (url.endsWith('.gif')) return 'image/gif';
    if (url.endsWith('.svg')) return 'image/svg+xml';
    if (url.endsWith('.webp')) return 'image/webp';
    if (url.endsWith('.avif')) return 'image/avif';
    if (url.endsWith('.ico')) return 'image/x-icon';
    if (url.endsWith('.heic') || url.endsWith('.heif')) return 'image/heif';

    // Audio
    if (url.endsWith('.mp3')) return 'audio/mpeg';
    if (url.endsWith('.wav')) return 'audio/wav';
    if (url.endsWith('.aac')) return 'audio/aac';
    if (url.endsWith('.ogg')) return 'audio/ogg';

    // Video
    if (url.endsWith('.mp4')) return 'video/mp4';
    if (url.endsWith('.webm')) return 'video/webm';
    if (url.endsWith('.ogv')) return 'video/ogg';

    // Fonts
    if (url.endsWith('.woff')) return 'font/woff';
    if (url.endsWith('.woff2')) return 'font/woff2';
    if (url.endsWith('.ttf')) return 'font/ttf';
    if (url.endsWith('.otf')) return 'font/otf';
    if (url.endsWith('.eot')) return 'application/vnd.ms-fontobject';

    // Documents
    if (url.endsWith('.pdf')) return 'application/pdf';
    if (url.endsWith('.txt')) return 'text/plain';
    if (url.endsWith('.csv')) return 'text/csv';
    if (url.endsWith('.xml')) return 'application/xml';
    if (url.endsWith('.md')) return 'text/markdown';

    // Archives
    if (url.endsWith('.zip')) return 'application/zip';
    if (url.endsWith('.tar')) return 'application/x-tar';
    if (url.endsWith('.gz')) return 'application/gzip';

    // Web Files
    if (url.endsWith('.html')) return 'text/html';
    if (url.endsWith('.webmanifest')) return 'application/manifest+json';
    if (url.endsWith('.map')) return 'application/json';  // Source maps

    return mime_type;
}

// Function to upload a batch of files using the JWT from the first response
async function uploadFilesBatch(jwt, fileHashes, fileMetadata) {
  const form = new FormData();

  for (const bucket of fileHashes) {
    bucket.forEach((fileHash) => {
      const fullPath = findMatch(fileHash, fileMetadata);
      const relPath = filesDirectory + "/" + fullPath;//path.basename(fullPath);
      const fileBuffer = fs.readFileSync(relPath);
      const base64Data = fileBuffer.toString("base64"); // Convert file to Base64

      form.append(
        fileHash,
        new File([base64Data], fileHash, {
          type: get_mime(fullPath),
        }),
        fileHash,
      );
    });

    const response = await fetch(
      \`https://api.cloudflare.com/client/v4/accounts/\${accountId}/workers/assets/upload?base64=true\`,
      {
        method: "POST",
        headers: {
          Authorization: \`Bearer \${jwt}\`,
        },
        body: form,
      },
    );

    const data = (await response.json());
    if (data && data.result.jwt) {
      return data.result.jwt;
    }
  }

  throw new Error("Should have received completion token");
}

// Function to make the POST request to start the assets upload session
async function startUploadSession() {
  const fileMetadata = gatherFileMetadata(filesDirectory);

  const requestBody = JSON.stringify({
    manifest: fileMetadata,
  });

  const url = \`https://api.cloudflare.com/client/v4/accounts/\${accountId}/workers/scripts/\${scriptName}/assets-upload-session\`;

  const response = await fetch(url, {
    method: "POST",
    headers: {
      Authorization: \`Bearer \${API_TOKEN}\`,
      "Content-Type": "application/json",
    },
    body: requestBody,
  });

  const data = (await response.json());
  const jwt = data.result.jwt;

  return {
    uploadToken: jwt,
    buckets: data.result.buckets,
    fileMetadata,
  };
}

// Begin the upload session by uploading a new manifest
const { uploadToken, buckets, fileMetadata } = await startUploadSession();

// If all files are already uploaded, a completion token will be immediately returned. Otherwise,
// we should upload the missing files
let completionToken = uploadToken;
if (buckets.length > 0) {
  completionToken = await uploadFilesBatch(uploadToken, buckets, fileMetadata);
}

console.log(uploadToken);

EOF

}

function bundle_worker() {
	entry_file="$1"
	out_dir="/tmp/cf_bundle"
	out_file="$out_dir/worker.bundle.mjs"
	entry_dir="$(cd "$(dirname "$entry_file")" && pwd)"
	project_root="$(pwd)"
	compat_date="${CF_COMPAT_DATE:-2024-09-23}"
	compat_flags="${CF_COMPAT_FLAGS:-nodejs_compat}"

	mkdir -p "$out_dir"

	# Ensure esbuild is available in /tmp/cf_bundle
	if ! node -e "require.resolve('esbuild')" >/dev/null 2>&1; then
		if [[ ! -f "$out_dir/package.json" ]]; then
			( cd "$out_dir" && npm init -y >/dev/null )
		fi
		( cd "$out_dir" && npm install esbuild unenv@2.0.0-rc.24 @cloudflare/unenv-preset@2.12.0 --legacy-peer-deps >/dev/null ) || exit 1
	fi

	# Optional: install extra deps into /tmp/cf_bundle (e.g. CF_BUNDLE_INSTALL="pg")
	if [[ -n "${CF_BUNDLE_INSTALL:-}" ]]; then
		( cd "$out_dir" && npm install ${CF_BUNDLE_INSTALL} --legacy-peer-deps >/dev/null ) || exit 1
	fi

	cat > "$out_dir/cf_bundle.mjs" <<'EOF'
import * as esbuild from "esbuild";
import assert from "node:assert";
import nodePath from "node:path";
import { builtinModules, createRequire } from "node:module";
import { defineEnv } from "unenv";
import { getCloudflarePreset, nonPrefixedNodeModules } from "@cloudflare/unenv-preset";

const require = createRequire(import.meta.url);

const entry = process.argv[2];
const outfile = process.argv[3];
const absWorkingDir = process.argv[4];
const nodePathArg = process.argv[5] || "";
const nodePaths = nodePathArg.split(":").filter(Boolean);
const compatibilityDate = process.argv[6] || "2024-09-23";
const compatibilityFlags = (process.argv[7] || "nodejs_compat").split(",").filter(Boolean);

const nodeBuiltins = new Set(
	builtinModules.map((m) => m.replace(/^node:/, ""))
);

const baseExternal = [
	"cloudflare:*",
	"node:*",
	...Array.from(nodeBuiltins),
	...Array.from(nodeBuiltins).map((m) => `node:${m}`),
];

const REQUIRED_NODE_BUILT_IN_NAMESPACE = "node-built-in-modules";
const REQUIRED_UNENV_ALIAS_NAMESPACE = "required-unenv-alias";
const nodeBuiltinsRe = new RegExp(`^(${nonPrefixedNodeModules.join("|")}|node:.+)$`);

const { alias, inject, external, polyfill } = defineEnv({
	presets: [
		getCloudflarePreset({ compatibilityDate, compatibilityFlags }),
		{ alias: { debug: "debug" } },
	],
	npmShims: true,
}).env;

const aliasAbsolute = {};
for (const [module, unresolvedAlias] of Object.entries(alias)) {
	try {
		aliasAbsolute[module] = require.resolve(unresolvedAlias);
	} catch {
		// alias target not installed, ignore
	}
}
const UNENV_ALIAS_RE = new RegExp(`^(${Object.keys(aliasAbsolute).join("|")})$`);

const hybridNodeCompatPlugin = {
	name: "hybrid-nodejs_compat",
	setup(build) {
		build.onResolve({ filter: nodeBuiltinsRe }, (args) => {
			if (args.kind === "require-call") {
				return { path: args.path, namespace: REQUIRED_NODE_BUILT_IN_NAMESPACE };
			}
			return null;
		});
		build.onLoad({ filter: /.*/, namespace: REQUIRED_NODE_BUILT_IN_NAMESPACE }, ({ path }) => ({
			contents: `import libDefault from "${path}";\nmodule.exports = libDefault;`,
			loader: "js",
		}));

		build.onResolve({ filter: UNENV_ALIAS_RE }, (args) => {
			const unresolvedAlias = alias[args.path];
			if (
				args.kind === "require-call" &&
				(unresolvedAlias.startsWith("unenv/npm/") ||
					unresolvedAlias.startsWith("unenv/mock/"))
			) {
				return { path: args.path, namespace: REQUIRED_UNENV_ALIAS_NAMESPACE };
			}
			return {
				path: aliasAbsolute[args.path],
				external: external.includes(unresolvedAlias),
			};
		});

		build.onLoad({ filter: /.*/, namespace: REQUIRED_UNENV_ALIAS_NAMESPACE }, ({ path }) => ({
			contents:
				`import * as esm from "${path}";\n` +
				`module.exports = Object.entries(esm)\n` +
				`  .filter(([k]) => k !== "default")\n` +
				`  .reduce((cjs, [k, value]) => Object.defineProperty(cjs, k, { value, enumerable: true }),\n` +
				`    "default" in esm ? esm.default : {});\n`,
			loader: "js",
		}));

		const UNENV_VIRTUAL_MODULE_RE = /_virtual_unenv_global_polyfill-(.+)$/;
		const prefix = nodePath.resolve(absWorkingDir, "._virtual_unenv_global_polyfill-");
		const injectsByModule = new Map();
		const virtualModulePathToSpecifier = new Map();

		for (const [injectedName, moduleSpecifier] of Object.entries(inject)) {
			const [module, exportName, importName] = Array.isArray(moduleSpecifier)
				? [moduleSpecifier[0], moduleSpecifier[1], moduleSpecifier[1]]
				: [moduleSpecifier, "default", "defaultExport"];

			if (!injectsByModule.has(module)) {
				injectsByModule.set(module, []);
				virtualModulePathToSpecifier.set(prefix + module.replaceAll("/", "-"), module);
			}
			injectsByModule.get(module).push({ injectedName, exportName, importName });
		}

		build.initialOptions.inject = [
			...(build.initialOptions.inject ?? []),
			...virtualModulePathToSpecifier.keys(),
			...polyfill.map((m) => require.resolve(m)),
		];

		build.onResolve({ filter: UNENV_VIRTUAL_MODULE_RE }, ({ path }) => ({ path }));
		build.onLoad({ filter: UNENV_VIRTUAL_MODULE_RE }, ({ path }) => {
			const module = virtualModulePathToSpecifier.get(path);
			assert(module, `Expected ${path} to map to a module specifier`);
			const injects = injectsByModule.get(module);
			assert(injects, `Expected ${module} to inject values`);
			const imports = injects.map(({ exportName, importName }) =>
				importName === exportName ? exportName : `${exportName} as ${importName}`
			);
			return {
				contents:
					`import { ${imports.join(", ")} } from "${module}";\n` +
					injects
						.map(({ injectedName, importName }) => `globalThis.${injectedName} = ${importName};`)
						.join("\n"),
			};
		});
	},
};

const allExternal = [...baseExternal, ...external];

try {
	await esbuild.build({
		entryPoints: [entry],
		outfile,
		bundle: true,
		format: "esm",
		platform: "browser",
		target: "es2024",
		conditions: ["workerd", "worker", "browser"],
		external: allExternal,
		absWorkingDir,
		nodePaths,
		plugins: [hybridNodeCompatPlugin],
		logLevel: "silent",
	});
} catch (err) {
	console.error(err?.message ?? String(err));
	process.exit(1);
}
EOF

	node_paths="$project_root/node_modules:$entry_dir/node_modules:$out_dir/node_modules"
	node "$out_dir/cf_bundle.mjs" "$entry_file" "$out_file" "$entry_dir" "$node_paths" "$compat_date" "$compat_flags"
	echo "$out_file"
}

function append_binding_json() {
	entry="$1"
	if [[ -z "${bindings_json:-}" ]]; then
		bindings_json="$entry"
	else
		bindings_json="$bindings_json,$entry"
	fi
}

if [[ -z $2 ]]; then
	help
	exit
fi


if [[ $2 == workers_list ]]; then
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == kv_namespaces_list ]]; then
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == d1_list ]]; then
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/d1/database \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == durable_list_namespaces ]]; then
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/durable_objects/namespaces \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == pages_projects ]]; then
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/pages/projects \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi


if [[ -z $3 ]]; then
	help
	exit
fi


if [[ $2 == workers_delete ]]; then
	name="$3"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name \
    -X DELETE \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == workers_deploy ]]; then
	name="$3"
	script_file="${4:-worker.js}"
	kv_namespace_id="$5"
	db_id="$6"
	durable_object_class="$7"
	asset_dir="$8"
	ai_binding="${CF_AI_BINDING:-${9:-}}"
	bindings_json=""
	bindings=""
	extra=""

	# Wrangler bundles by default; do the same unless explicitly disabled.
	# Set CF_NO_BUNDLE=1 to upload the file as-is.
	bundled_file="$script_file"
	bundled_name="$script_file"
	if [[ -z "${CF_NO_BUNDLE:-}" ]]; then
		echo
		echo "bundling $script_file"
		if ! bundled_file="$(bundle_worker "$script_file")"; then
			echo "bundle failed; aborting deploy"
			exit 1
		fi
		if [[ ! -s "$bundled_file" ]]; then
			echo "bundle output missing; aborting deploy"
			exit 1
		fi
		bundled_name="$(basename "$bundled_file")"
	fi

	if [[ ! -z $asset_dir ]]; then
		append_binding_json '{"name":"ASSETS","type":"assets"}'
	fi
	if [[ ! -z $asset_dir ]]; then
		echo
		echo "uploading assets $name $asset_dir"
		jwt=$(upload_asset "$name" "$asset_dir")
		extra="$extra"',
		"assets": {
	    "jwt": "'"$jwt"'"
	  }
		'
	fi

	if [[ ! -z $kv_namespace_id ]]; then
		append_binding_json '{"type":"kv_namespace","name":"KV","namespace_id":"'"$kv_namespace_id"'"}'
	elif [[ ! -z $db_id ]]; then
		append_binding_json '{"type":"d1","name":"DB","id":"'"$db_id"'"}'
	elif [[ ! -z $durable_object_class ]]; then
		append_binding_json '{"type":"durable_object_namespace","name":"MY_DURABLE_OBJECT","class_name":"'"$durable_object_class"'"}'

		if ! curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/durable_objects/namespaces -H "Authorization: Bearer $API_TOKEN" | grep "$durable_object_class"; then
			extra="$extra"',
			"migrations": 
				{
					"tag": "v1",
	      	"new_sqlite_classes": ["'$durable_object_class'"]				
				}
		'
		fi
	fi

	if [[ ! -z $ai_binding ]]; then
		ai_binding_json='{"name":"'"$ai_binding"'","type":"ai"'
		ai_binding_json="$ai_binding_json}"
		append_binding_json "$ai_binding_json"
	fi

	if [[ ! -z $bindings_json ]]; then
		bindings=',
		  "bindings": [
		    '"$bindings_json"'
		  ]
		'
	fi

	metadata_file=$(mktemp) || exit 1
	trap 'rm -f -- "$metadata_file"' EXIT
	cat > "$metadata_file" <<EOF
{
  "main_module": "$bundled_name",
  "compatibility_date": "2024-09-23",
  "compatibility_flags": [
  	  "nodejs_compat"
   ]
   $bindings
   $extra
}
EOF

	echo
	echo "deploying $name $script_file $metadata_file"

	curl -X PUT \
	  -H "Authorization: Bearer $API_TOKEN" \
	  -H "Content-Type: multipart/form-data" \
	  -F "metadata=@$metadata_file;type=application/json" \
	  -F "$bundled_name=@$bundled_file;type=application/javascript+module" \
	  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name"

	echo
	echo "enabling workers.dev subdomain"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/subdomain \
	-H "Authorization: Bearer $API_TOKEN" \
    -H 'Content-Type: application/json' \
    -d '{
      "enabled": true,
      "previews_enabled": false
    }'
fi

if [[ $2 == workers_secret_put ]]; then
	name="$3"
	k="$4"
	v="$5"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/secrets \
    -X PUT \
    -H 'Content-Type: application/json' \
    -H "Authorization: Bearer $API_TOKEN" \
    -d '{
      "name": "'"$k"'",
      "text": "'"$v"'",
      "type": "secret_text"
    }'
fi

if [[ $2 == workers_cron_put ]]; then
	name="$3"
	if [[ -z "$name" || $# -lt 4 ]]; then
		echo "Usage: cloudflare.sh <account> workers_cron_put <name> '<cron>' ['<cron>' ...]" >&2
		exit 1
	fi

	# Cloudflare replaces the entire list in a single PUT.
	schedules=$(node -e '
		const crons = process.argv.slice(1).map(value => value.trim());
		if (crons.some(cron => !cron || cron.split(/\s+/).length !== 5)) {
			console.error("Quote each five-field cron expression separately.");
			process.exit(1);
		}
		console.log(JSON.stringify(crons.map(cron => ({ cron }))));
	' -- "${@:4}") || exit 1

	curl "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/schedules" \
		-X PUT \
		-H 'Content-Type: application/json' \
		-H "Authorization: Bearer $API_TOKEN" \
		-d "$schedules"
	exit $?
fi

if [[ $2 == workers_cron_list ]]; then
	name="$3"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/schedules \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == workers_tail_list ]]; then
	name="$3"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/tails \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi


if [[ $2 == workers_tail_start ]]; then
	name="$3"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/tails \
	-H 'Content-Type: application/json' \
    -H "Authorization: Bearer $API_TOKEN" \
    -d '{}' 
	exit
fi

if [[ $2 == workers_tail_connect ]]; then
	tail_id="$3"
	node -e "
	  const ws = new WebSocket('wss://tail.developers.workers.dev/$tail_id', 'trace-v1');
	  ws.addEventListener('open', () => { console.log('Connected to server'); });
	  ws.addEventListener('message', async (event) => { console.log('-------');console.log(await event.data.text()); });
	  ws.addEventListener('close', ()=>console.log('close'));
	  ws.addEventListener('error', (e)=>console.log(e));
	"
fi

if [[ $2 == workers_tail_delete ]]; then
	name="$3"
	tail_id="$4"

	curl -X DELETE \
	-H 'Content-Type: application/json' \
  -H "Authorization: Bearer $API_TOKEN" \
  https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/tails/$tail_id
	exit
fi

if [[ $2 == log ]]; then
	name="$3"

	api_result="$(curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/scripts/$name/tails \
	-H 'Content-Type: application/json' \
    -H "Authorization: Bearer $API_TOKEN" \
    -d '{}')"

	tail_id=""
	while IFS= read -r line; do
	  # Regex explanation:
	  # \"id\"          : Match literal "id"
	  # [[:space:]]*  : Match zero or more whitespace characters
	  # :               : Match literal colon
	  # [[:space:]]*  : Match zero or more whitespace characters
	  # \"              : Match literal opening double quote for the value
	  # ([^"]+)         : Capture group 1: Match one or more characters that are NOT a double quote (this is the ID)
	  # \"              : Match literal closing double quote for the value
	  if [[ "$line" =~ \"id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
	    tail_id="${BASH_REMATCH[1]}" # The first captured group
	    break # Found it, no need to read further
	  fi
	done <<< "$api_result"


	node -e "
	  const ws = new WebSocket('wss://tail.developers.workers.dev/$tail_id', 'trace-v1');
	  ws.addEventListener('open', () => { console.log('Connected to server'); });
	  ws.addEventListener('message', async (event) => { console.log('-------');console.log(await event.data.text()); });
	  ws.addEventListener('close', ()=>console.log('close'));
	  ws.addEventListener('error', (e)=>console.log(e));
	"
	exit
fi


if [[ $2 == durable_list ]]; then
	namespace_id="$3"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/workers/durable_objects/namespaces/$namespace_id/objects \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == kv_namespaces_create ]]; then
	name="$3"

	curl -X POST \
	  -H "Authorization: Bearer $API_TOKEN" \
	  -H "Content-Type: application/json" \
	  -d '{
      	"title": "'"$name"'"
       }' \
	  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces"
fi

if [[ $2 == kv_namespaces_delete ]]; then
	namespace_id="$3"

	curl -X DELETE \
	  -H "Authorization: Bearer $API_TOKEN" \
	  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces/$namespace_id"
fi

if [[ $2 == kv_namespaces_list_keys ]]; then
	namespace_id="$3"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces/$namespace_id/keys \
    -H "Authorization: Bearer $API_TOKEN" 
	exit
fi

if [[ $2 == kv_namespaces_put ]]; then
	namespace_id="$3"
	k="$4"
	v="$5"
	
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces/$namespace_id/bulk \
    -X PUT \
    -H 'Content-Type: application/json' \
    -d '[
      {
        "key": "'"$k"'",
        "value": "'"$v"'"
      }
    ]' \
    -H "Authorization: Bearer $API_TOKEN" 
fi

if [[ $2 == kv_namespaces_del ]]; then
	namespace_id="$3"
	k="$4"
	
	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces/$namespace_id/bulk/delete \
    -H 'Content-Type: application/json' \
    -d '[ "'"$k"'" ]' \
    -H "Authorization: Bearer $API_TOKEN" 
fi

if [[ $2 == kv_namespaces_get ]]; then
	namespace_id="$3"
	k="$4"

	curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces/$namespace_id/values/$k \
    -H "Authorization: Bearer $API_TOKEN" 

	# curl https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/storage/kv/namespaces/$namespace_id/bulk/get \
    # -H 'Content-Type: application/json' \
    # -d '{
    #   "keys": [
    #     "'"$k"'"
    #   ]
    # }' \
    # -H "Authorization: Bearer $API_TOKEN" 
fi


if [[ $2 == d1_create ]]; then
	dbname="$3"
	location="$4"
	if [[ ! -z $location ]]; then
		location=',"primary_location_hint": "'$location'"'
	fi

	curl -X POST \
	  -H "Authorization: Bearer $API_TOKEN" \
	  -H "Content-Type: application/json" \
	  -d '{
      "name": "'$dbname'"
      '"$location"'
    }' \
	  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/d1/database"
fi

if [[ $2 == d1_delete ]]; then
	db_id="$3"

	curl -X POST \
	  -H "Authorization: Bearer $API_TOKEN" \
	  -X DELETE	\
	  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/d1/database/$db_id"
fi

if [[ $2 == d1_query ]]; then
	db_id="$3"
	sql="$4"

	curl -X POST \
	  -H "Authorization: Bearer $API_TOKEN" \
	  -H "Content-Type: application/json" \
	  -d '{
      "sql": "'"$sql"'"
    }' \
	  "https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/d1/database/$db_id/query"
fi

if [[ $2 == d1_export ]]; then
	db_id="$3"

	url=$(API_TOKEN="$API_TOKEN" ACCOUNT_ID="$ACCOUNT_ID" DB_ID="$db_id" node --input-type=module <<'EOF'
	let current_bookmark, _result;
	while (true) {
		let body = {"output_format": "polling"};
		if (current_bookmark)
			body.current_bookmark = current_bookmark;
		body = JSON.stringify(body);

		const {result:{status, at_bookmark,result}} = await fetch(`https://api.cloudflare.com/client/v4/accounts/${process.env.ACCOUNT_ID}/d1/database/${process.env.DB_ID}/export`, {method:"POST", body, headers:{"content-type":"application/json","Authorization":"Bearer " + process.env.API_TOKEN}}).then(res=>res.json());
		 if (status == 'active') {
		 		current_bookmark = at_bookmark;
		 		await new Promise(r=>setTimeout(r,1000));
		 		continue;
			}
			_result = result;
			break;
	}
	console.log(_result.signed_url)

EOF
	) || exit 1
	output_file="${4:-d1-export.sql}"
	(umask 077; curl -f -o "$output_file" "$url") || exit 1
	echo "$output_file"

fi


if [[ $2 == test ]]; then
	db_id="$3"

	API_TOKEN="$API_TOKEN" ACCOUNT_ID="$ACCOUNT_ID" DB_ID="$db_id" node --input-type=module <<'EOF'
	let current_bookmark, _result;
	while (true) {
		let body = {"output_format": "polling"};
		if (current_bookmark)
			body.current_bookmark = current_bookmark;
		body = JSON.stringify(body);

		const text = await fetch(`https://api.cloudflare.com/client/v4/accounts/${process.env.ACCOUNT_ID}/d1/database/${process.env.DB_ID}/export`, {method:"POST", body, headers:{"content-type":"application/json","Authorization":"Bearer " + process.env.API_TOKEN}}).then(res=>res.text());
		console.log(text);
			break;
	}

EOF

fi


if [[ $2 == pages_projects_create ]]; then
	project_name="$3" 

	curl -X POST \
	  -H "Authorization: Bearer $API_TOKEN" \
	  -H "Content-Type: application/json" \
	  -d '{
      "name": "'"$project_name"'",
      "production_branch": "main"
    }' \
	  https://api.cloudflare.com/client/v4/accounts/$ACCOUNT_ID/pages/projects
fi

# api is not documented...
# adapted with gemini-cli from https://github.com/adamburgess/cloudflare-pages-direct-uploader
# needs: brew install b3sum
# html must have <!DOCTYPE html> (mime..)
# todo: upload dir
if [[ $2 == pages_deploy ]]; then
	project_name="$3"
	file="$4"


  # ======================================================================
	CLOUDFLARE_API_KEY="$API_TOKEN"
	CLOUDFLARE_ACCOUNT_ID="$ACCOUNT_ID"
	CLOUDFLARE_PROJECT_NAME="$project_name"
	FILE_PATH="$file"

	set -euo pipefail

	# --- 1. Get JWT ---
	echo "Requesting JWT..."
	# Fetch project info first to check production branch setting
	PROJECT_INFO=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$CLOUDFLARE_PROJECT_NAME" \
	     -H "Authorization: Bearer $CLOUDFLARE_API_KEY")
	PRODUCTION_BRANCH=$(echo "$PROJECT_INFO" | jq -r '.result.production_branch')
	echo "Project Production Branch: $PRODUCTION_BRANCH"
	JWT_RESPONSE=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$CLOUDFLARE_PROJECT_NAME/upload-token" \
	     -H "Authorization: Bearer $CLOUDFLARE_API_KEY")
	JWT=$(echo "$JWT_RESPONSE" | jq -r '.result.jwt')
	# --- 2. Compute Hash ---
	echo "Computing file hash..."
	FILE_CONTENT_B64=$(base64 -i "$FILE_PATH")
	FILE_EXTENSION="${FILE_PATH##*.}"
	HASH_INPUT="$FILE_CONTENT_B64$FILE_EXTENSION"
	HASH=$(echo -n "$HASH_INPUT" | b3sum | awk '{print $1}' | cut -c 1-32)
	echo "File hash: $HASH"


	# --- 3. Check for Missing Hashes ---
	echo "Checking for missing hashes..."
	MISSING_HASHES_RESPONSE=$(curl -s -X POST "https://api.cloudflare.com/client/v4/pages/assets/check-missing" \
	     -H "Authorization: Bearer $JWT" \
	     -H "Content-Type: application/json" \
	     --data "{\"hashes\":[\"$HASH\"]}")
	MISSING_HASHES=$(echo "$MISSING_HASHES_RESPONSE" | jq -r '.result | join(" ")')
	echo "Missing hashes response: $MISSING_HASHES_RESPONSE"

	if [[ " $MISSING_HASHES " == *" $HASH "* ]]; then
	  # --- 4. Upload File ---
	  echo "File hash is missing. Uploading file..."
	  CONTENT_TYPE=$(file -b --mime-type "$FILE_PATH")
	  UPLOAD_RESPONSE=$(curl -s -X POST "https://api.cloudflare.com/client/v4/pages/assets/upload" \
	       -H "Authorization: Bearer $JWT" \
	       -H "Content-Type: application/json" \
	       --data "[{\"key\":\"$HASH\",\"value\":\"$FILE_CONTENT_B64\",\"metadata\":{\"contentType\":\"$CONTENT_TYPE\"},\"base64\":true}]")
	  echo "Upload response: $UPLOAD_RESPONSE"
	  echo "File uploaded."
	else
	  echo "File hash already exists. Skipping upload."
	fi

	# --- 4.5. Upsert Hashes ---
	# is this needed?
	# echo "Upserting hashes..."
	# UPSERT_RESPONSE=$(curl -s -X POST "https://api.cloudflare.com/client/v4/pages/assets/upsert-hashes" \
	#      -H "Authorization: Bearer $JWT" \
	#      -H "Content-Type: application/json" \
	#      --data "{\"hashes\":[\"$HASH\"]}")
	# # echo "Upsert response: $UPSERT_RESPONSE"

	# --- 5. Create Deployment ---
	echo "Creating deployment..."
	MANIFEST="{\"/$(basename "$FILE_PATH")\":\"$HASH\"}"
	echo "$MANIFEST"
	DEPLOYMENT_RESPONSE=$(curl -s -X POST "https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$CLOUDFLARE_PROJECT_NAME/deployments" \
	     -H "Authorization: Bearer $CLOUDFLARE_API_KEY" \
	     -F "manifest=$MANIFEST" \
	     -F "branch=main")
	#echo "Deployment Response: $DEPLOYMENT_RESPONSE"
	DEPLOYMENT_ID=$(echo "$DEPLOYMENT_RESPONSE" | jq -r '.result.id')
	DEPLOYMENT_URL=$(echo "$DEPLOYMENT_RESPONSE" | jq -r '.result.url')
	echo "Deployment successful! URL: $DEPLOYMENT_URL"	

# 	echo "Inspection URL: $DEPLOYMENT_URL"
# 	echo "Waiting for deployment to complete..."
	
# 	while true; do
# 		sleep 3
# 		STATUS_RESPONSE=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$CLOUDFLARE_PROJECT_NAME/deployments/$DEPLOYMENT_ID" \
# 		     -H "Authorization: Bearer $CLOUDFLARE_API_KEY")
		
# 		STAGE_NAME=$(echo "$STATUS_RESPONSE" | jq -r '.result.latest_stage.name')
# 		STAGE_STATUS=$(echo "$STATUS_RESPONSE" | jq -r '.result.latest_stage.status')
		
# 		if [[ "$STAGE_NAME" == "deploy" && "$STAGE_STATUS" == "success" ]]; then
# 			echo "Deployment success!"
			
# 			ALIASES=$(echo "$STATUS_RESPONSE" | jq -r '.result.aliases // [] | .[]')
			
# 			if [[ -z "$ALIASES" ]]; then
# 				echo "Aliases missing in deployment response. Fetching project info..."
# 				PROJECT_RESP=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$CLOUDFLARE_PROJECT_NAME" \
# 				     -H "Authorization: Bearer $CLOUDFLARE_API_KEY")
# 				SUBDOMAIN=$(echo "$PROJECT_RESP" | jq -r '.result.subdomain')
# 				if [[ -n "$SUBDOMAIN" && "$SUBDOMAIN" != "null" ]]; then
# 					echo "Live URL: https://$SUBDOMAIN"
# 				else
# 					echo "Could not determine live URL. Check Cloudflare Dashboard."
# 				fi
# 			else
# 				echo "Live URLs:"
# 				echo "$ALIASES"
# 			fi
# 			break
# 		elif [[ "$STAGE_STATUS" == "failure" ]]; then
# 			echo "Deployment failed!"
# 			echo "$STATUS_RESPONSE" | jq .
# 			exit 1
# 		else
# 			echo "Status: $STAGE_NAME ($STAGE_STATUS)..."
# 		fi
# 	done
# 	# ======================================================================
fi
