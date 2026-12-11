import { base } from '$app/paths';

/** Release facts the page shows. `version` stays null until the Cohere release is numbered; the
 *  page leaves the version out rather than show a placeholder. `latest` is the alias
 *  client/scripts/release.sh copies the newest DMG over. */
export const download = {
	version: '2.0.0' as string | null,
	url: `${base}/downloads/BetterVoice2-latest.dmg`,
	minMacOS: 'macOS 26 Tahoe',
	size: 'about 20 MB'
};
