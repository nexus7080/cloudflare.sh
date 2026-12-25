# cloudflare.sh

A Bash CLI for managing Cloudflare Workers, KV, D1, Durable Objects, and Pages. Choose an account by name on each command.

## Setup

Basic commands use Bash, curl, and standard Unix utilities including awk and readlink. Run these commands in the directory containing the script.

```bash
chmod +x cloudflare.sh
touch cloudflare.toml
chmod 600 cloudflare.toml
```

Open `cloudflare.toml` in your editor and add a section for each account. Replace both placeholders with your Cloudflare account ID and [API token](https://developers.cloudflare.com/fundamentals/api/get-started/account-owned-tokens/). Grant only the permissions you need.

```toml
[demo]
account_id = "YOUR_ACCOUNT_ID"
api_token = "YOUR_API_TOKEN"
```

Use simple section names (letters, digits, underscores, or hyphens) and single-line quoted values without spaces or escapes. The built-in reader supports this account format and `#` comments.

The script looks beside the original script file for credentials, even when launched through a symlink. The section name, such as `demo`, is the first argument.

## Usage

Run `./cloudflare.sh` without arguments for the command list and the account names from your local `cloudflare.toml`. Start with a read-only request for a resource your token can access.

```bash
./cloudflare.sh demo workers_list
./cloudflare.sh demo kv_namespaces_list
./cloudflare.sh demo d1_list
./cloudflare.sh demo durable_list_namespaces
./cloudflare.sh demo pages_projects
```

To deploy a Worker named `hello` from a local file, run the following command. This creates or updates the Worker and enables its workers.dev subdomain.

```bash
./cloudflare.sh demo workers_deploy hello worker.js
```

- Worker bundling uses Node.js and npm and can install dependencies automatically. Set `CF_NO_BUNDLE=1` for a ready-to-upload module.
- Asset uploads, live logs, cron updates, and D1 exports use Node.js. Use a recent release with built-in WebSocket support for live logs.
- Pages deployment uploads a single file and uses `jq`, `b3sum`, `base64`, and `file`.
- `d1_export <db_id> [output.sql]` writes to `d1-export.sql` in the current directory by default. An existing output file will be overwritten.

## Keeping data private

Git ignores the local credentials file and the default export at the repository root. Keep backups and custom exports out of version control. Check staged changes before publishing. If a token was exposed, revoke it and create a replacement.

Use a separate directory for public Worker assets. The uploader recursively reads that directory and does not apply Git ignore rules. Avoid sharing raw logs, tail URLs, or shell traces. Command arguments, including secret values, can appear in process listings and shell history.

