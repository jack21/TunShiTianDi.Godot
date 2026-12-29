#!/usr/bin/env bash
# Write cloud_saves.json from the macOS keychain, so that an export can sync its records with a private
# GitHub repository. Without a stored token the file is removed and the game keeps its records local.
#
# The token is a fine-grained one limited to that repository, with "Contents: read and write". Store it with
#   security add-generic-password -U -a <github user> -s tunshitiandi-saves -w
# Exports contain the token. Delete cloud_saves.json after the export and do not publish the result.
set -euo pipefail

cd "$(dirname "$0")/.."
owner=${CLOUD_SAVES_OWNER:-jack21}
repository=${CLOUD_SAVES_REPOSITORY:-$owner/tunshitiandi-saves}
rm -f cloud_saves.json
if ! token=$(security find-generic-password -a "$owner" -s tunshitiandi-saves -w 2>/dev/null); then
	echo "No save sync token in the keychain. This build keeps its records local." >&2
	exit 0
fi
(umask 077; printf '{"repository": "%s", "token": "%s"}\n' "$repository" "$token" > cloud_saves.json)
echo "Save sync enabled for $repository"
