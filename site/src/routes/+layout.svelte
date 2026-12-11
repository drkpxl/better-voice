<script lang="ts">
	import '../app.css';
	import { base } from '$app/paths';
	import { download } from '$lib/release';

	let { children } = $props();
</script>

<a class="skip" href="#download">Skip to download</a>

<header class="bar">
	<div class="bar-in">
		<a class="brand" href="{base}/"
			><img src="{base}/icon.png" alt="" width="28" height="28" /><span>Better Voice</span></a
		>
		<a class="btn btn-sm" href={download.url}>Download</a>
	</div>
</header>

{@render children()}

<footer>
	<div class="end" aria-hidden="true"><span class="mono">02:31</span><span class="caret"></span></div>
	<p>
		Better Voice is a <a href="https://baselinemakes.com">Baseline Makes</a> project. Speech
		recognition by Cohere Transcribe 2 Nano. &copy; 2026.
	</p>
	<p><a href="https://github.com/drkpxl/better-voice">Source on GitHub</a></p>
</footer>
