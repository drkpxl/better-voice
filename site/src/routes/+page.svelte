<script lang="ts">
	import { onMount } from 'svelte';
	import { download } from '$lib/release';
	import { startPage } from '$lib/transcript';

	const siteUrl = 'https://voice.baselinemakes.com/';
	const title = 'Better Voice: free, private dictation and meeting notes for your Mac';
	const description =
		'Press one key, talk, and your words appear wherever you are typing. Record a meeting and get a written transcript of who said what. Free, and it all happens on your Mac.';

	let hero: HTMLElement;
	let heroBubble: HTMLElement;
	let mainBubble: HTMLElement;
	let screen: HTMLElement;

	onMount(() => startPage({ hero, heroBubble, mainBubble, screen }));
</script>

<svelte:head>
	<title>{title}</title>
	<meta name="description" content={description} />
	<link rel="canonical" href={siteUrl} />
	<meta property="og:type" content="website" />
	<meta property="og:site_name" content="Better Voice" />
	<meta property="og:title" content={title} />
	<meta property="og:description" content={description} />
	<meta property="og:url" content={siteUrl} />
	<meta property="og:image" content={`${siteUrl}og.png`} />
	<meta property="og:image:width" content="1200" />
	<meta property="og:image:height" content="630" />
	<meta
		property="og:image:alt"
		content="Better Voice: Talk. It types. Free dictation and meeting notes for your Mac."
	/>
	<meta name="twitter:image" content={`${siteUrl}og.png`} />
	<meta name="twitter:card" content="summary_large_image" />
</svelte:head>

<main id="top">
	<!-- 00:00 hero -->
	<section class="turn hero in" data-time="00:00" aria-labelledby="h-hero">
		<div class="who who-in"><span class="t">00:00</span>Better Voice</div>
		<div class="body hero-body">
			<p class="eyebrow">Free · Private · For Mac</p>
			<h1 id="h-hero" bind:this={hero}>Talk. It types. Nothing leaves your Mac.</h1>
			<div class="hero-cols">
				<div>
					<p class="lede">
						Better Voice turns what you say into text, anywhere on your Mac. Press one key, talk,
						and your words show up wherever you're typing. It can also write up your meetings,
						with who said what. It's free, and it all happens on your Mac, so your voice never
						goes to anyone's servers.
					</p>
					<div class="cta-row">
						<a class="btn btn-hero" href={download.url}>Download for Mac</a>
						<a class="btn btn-ghost" href="#t-live">See it work</a>
					</div>
					<p class="cta-meta">
						Free · {download.minMacOS} or later · Mac with Apple silicon · {download.size}, plus a one-time
						download of the speech model
					</p>
				</div>
				<div class="hero-bubble">
					<p class="label">Example</p>
					<div class="bubble" bind:this={heroBubble} aria-hidden="true"><div class="inner"></div></div>
				</div>
			</div>
		</div>
	</section>

	<!-- 00:12 live transcript -->
	<section class="turn" id="t-live" data-time="00:12" aria-labelledby="h-live">
		<div class="who who-in"><span class="t">00:12</span>As you talk</div>
		<div class="body wide">
			<h2 id="h-live">See your words as you say them.</h2>
			<p class="lede narrow">
				Your words appear on screen while you're still talking. Better Voice keeps listening and
				sharpens its guess as it hears more of the sentence, so a word can change a moment later
				once it has the full picture. When you finish a sentence, it settles. Words that might
				still change are a shade lighter, so you always know where things stand.
			</p>
			<div class="bubble tall" bind:this={mainBubble} aria-hidden="true"><div class="inner"></div></div>

			<figure class="screen-demo">
				<div class="screen" bind:this={screen} data-pos="bottom" data-look="light" aria-hidden="true">
					<div class="menubar"></div>
					<div class="win">
						<div class="win-bar"><i></i><i></i><i></i></div>
						<p class="win-text">Hi team, quick update on the launch<span class="caret"></span></p>
					</div>
					<div class="mini"><span class="m-lock">Hi team, quick update on the</span> <span class="m-prog">launch</span></div>
					<div class="dock"></div>
				</div>
				<figcaption>
					<span class="pos-labels" aria-hidden="true"
						><span data-p="top">Top</span><span data-p="middle">Middle</span><span data-p="bottom"
							>Bottom</span
						></span
					>
					Put the live transcript at the top, middle or bottom of your screen, in light or dark.
				</figcaption>
			</figure>
		</div>
	</section>

	<!-- 00:31 dictation -->
	<section class="turn" data-time="00:31" aria-labelledby="h-dict">
		<div class="who who-in"><span class="t">00:31</span>Dictation</div>
		<div class="body">
			<h2 id="h-dict">One key. Talk. Done.</h2>
			<p class="lede">
				Press one key on your keyboard and Better Voice starts listening. Press it again and your
				words are typed right where your cursor is: an email, a message, a document, a search box.
				It works in any app. If you'd rather, hold the key while you talk and let go when you're
				done.
			</p>
			<ul class="facts bullets">
				<li>
					<strong>Wandered off mid-sentence?</strong> If you click into another window while you're
					talking, your words still go back to where you started.
				</li>
				<li><strong>Changed your mind?</strong> Press Esc and nothing gets typed.</li>
				<li>"Um" and "uh" are left out, so your writing reads the way you meant it.</li>
				<li>Teach it the names and words you use, and it spells them your way every time.</li>
				<li>Anything you've copied stays on your clipboard.</li>
				<li>Your last ten dictations are saved in the menu bar, in case you need one again.</li>
			</ul>
		</div>
	</section>

	<!-- 00:48 meetings -->
	<section class="turn" data-time="00:48" aria-labelledby="h-meet">
		<div class="who who-in"><span class="t">00:48</span>Meetings</div>
		<div class="body wide">
			<h2 id="h-meet">Meeting notes that know who's talking.</h2>
			<p class="lede narrow">
				Hit record when your call starts, or drop in a recording you already have. Better Voice
				writes down everything that was said and sorts it by who said it. The first time, you tell
				it whose voice is whose. After that it remembers them, so next week's meeting already has
				everyone's names on it.
			</p>

			<div class="sample" role="group" aria-label="Illustration of a meeting transcript">
				<div class="line">
					<div class="sp">You<span>00:04</span></div>
					<p class="tx">Thanks for making time. I want to get through the launch checklist first.</p>
				</div>
				<div class="line">
					<div class="sp">Carol<span>00:11</span></div>
					<p class="tx">Sounds good. The download page is the last open item.</p>
				</div>
				<div class="line">
					<div class="sp">You<span>00:16</span></div>
					<p class="tx">Let's look at that now.</p>
				</div>
			</div>
			<h3>Made for real meetings</h3>
			<ul class="facts bullets">
				<li>
					Works with whatever you meet on: Zoom, Google Meet, Teams, FaceTime or a phone call
					through your Mac.
				</li>
				<li>No bot joins your call, so there's nothing for anyone else to approve.</li>
				<li>Every line has a timestamp, so you can find the moment you're looking for.</li>
				<li>Copy the whole transcript with one click, or save it as a file.</li>
				<li>If the room goes quiet for 30 seconds, it asks whether you meant to stop recording.</li>
			</ul>
		</div>
	</section>

	<!-- 01:05 model -->
	<section class="turn" data-time="01:05" aria-labelledby="h-model">
		<div class="who who-in"><span class="t">01:05</span>The model</div>
		<div class="body wide">
			<h2 id="h-model">A better model, from closer to home.</h2>
			<p class="lede narrow">
				The listening is done by Cohere Transcribe 2 Nano, a speech model from Cohere, an AI
				company based in Toronto. Cohere released it openly on December 7, 2026, and it's one of
				the most accurate speech models anyone can run on their own computer. It's also small
				enough to run right on your Mac, so once it's downloaded, Better Voice doesn't need the internet
				to understand you.
			</p>

			<table class="wer">
				<caption>How often each model gets an English word wrong. Lower is better.</caption>
				<tbody>
					<tr class="me-row">
						<th scope="row">Cohere Transcribe 2 Nano <span class="small">(in Better Voice)</span></th>
						<td class="bar"><div class="track me"><i style="width:66.6%"></i></div></td>
						<td class="n">5.22%</td>
					</tr>
					<tr>
						<th scope="row">NVIDIA Parakeet TDT 0.6B v3</th>
						<td class="bar"><div class="track"><i style="width:81.4%"></i></div></td>
						<td class="n">6.38%</td>
					</tr>
					<tr>
						<th scope="row">OpenAI Whisper large-v3</th>
						<td class="bar"><div class="track"><i style="width:100%"></i></div></td>
						<td class="n">7.84%</td>
					</tr>
				</tbody>
			</table>
			<p class="cap narrow">
				Word error rate on the seven public English sets of the
				<a href="https://huggingface.co/spaces/hf-audio/open_asr_leaderboard">Open ASR Leaderboard</a>.
				Nano and Parakeet from Cohere's
				<a href="https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano">model card</a>; Whisper
				large-v3 from Cohere's published 3.45-point gap to Transcribe 2 (4.39%). Figures as published
				December 7, 2026.
			</p>

			<ul class="facts">
				<li>
					Its bigger sibling, Transcribe 2, is the most accurate open speech model on the Hugging
					Face Open ASR Leaderboard.
					<span class="fn">[<a href="https://cohere.com/blog/transcribe-2">Cohere</a>]</span>
				</li>
				<li>
					Nano beats NVIDIA's Parakeet, the model earlier versions of Better Voice used, on every
					test Cohere published, including accents, long recordings and noisy rooms.
					<span class="fn"
						>[<a href="https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano">model card</a
						>]</span
					>
				</li>
				<li>
					On English, it beats two paid cloud services: ElevenLabs Scribe v3 and Mistral Voxtral
					Mini Transcribe 3.
					<span class="fn">[<a href="https://cohere.com/blog/transcribe-2">Cohere</a>]</span>
				</li>
				<li>
					It doesn't make things up when nobody is talking. Given clips with no speech, it typed
					something less than 1% of the time.
					<span class="fn"
						>[<a href="https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano">model card</a
						>]</span
					>
				</li>
			</ul>
			<p class="langs narrow">
				<span class="k">Speaks 14 languages</span>English, French, German, Italian, Spanish,
				Portuguese, Greek, Dutch, Polish, Chinese (Mandarin), Japanese, Korean, Vietnamese and Arabic.
			</p>
		</div>
	</section>

	<!-- 01:32 small and fast -->
	<section class="turn" data-time="01:32" aria-labelledby="h-fast">
		<div class="who who-in"><span class="t">01:32</span>Speed</div>
		<div class="body wide">
			<h2 id="h-fast">Small, fast, and easy on your Mac.</h2>
			<p class="lede narrow">
				The first time you open Better Voice, it downloads its speech model, about 570 MB, once.
				After that it uses about 0.7 GB of memory while it's ready to listen, and about 1 GB at the
				busiest point of a long meeting.
			</p>
			<ul class="log">
				<li><span class="v">about 7 s</span><span>to write up a 26-minute meeting</span></li>
				<li><span class="v">about 35 ms</span><span>for each live update while you talk</span></li>
				<li><span class="v">under 0.2 s</span><span>to get ready when you open it</span></li>
			</ul>
			<p class="cap">Measured by us on an M5 Max Mac Studio, December 2026.</p>
		</div>
	</section>

	<!-- 01:50 private -->
	<section class="turn" data-time="01:50" aria-labelledby="h-priv">
		<div class="who who-in"><span class="t">01:50</span>Privacy</div>
		<div class="body">
			<h2 id="h-priv">Your voice stays on your Mac.</h2>
			<p class="lede">
				Everything happens on your Mac: the listening, the writing, and working out who said what.
				There's no account to create, nothing gets uploaded, and we never hear a word of it. It even
				works on a plane.
			</p>
			<div class="fine">
				<span class="k">The fine print</span>
				<p>
					Better Voice uses the internet for three things. The first time you open it, it downloads
					the speech model (about 570 MB) from Hugging Face, where Cohere's model is published. The
					first time you record a meeting, it downloads two small helper files (about 25 MB) for
					telling voices apart. And it checks for updates. Your recordings and transcripts never
					leave your Mac.
				</p>
			</div>
		</div>
	</section>

	<!-- 02:04 free -->
	<section class="turn" data-time="02:04" aria-labelledby="h-free">
		<div class="who who-in"><span class="t">02:04</span>Price</div>
		<div class="body">
			<h2 id="h-free">Free. Really.</h2>
			<p class="lede">
				No subscription, no trial, no account, no upsell. Better Voice is open source, so anyone can
				see exactly how it works.
			</p>
			<p><a class="inline-link" href="https://github.com/drkpxl/better-voice">See the code on GitHub</a></p>
			<h3>Works with Shortcuts</h3>
			<p class="small" style="margin:0;color:var(--live)">
				Start dictating, record a meeting or turn an audio file into text from the Shortcuts app or
				Spotlight.
			</p>
		</div>
	</section>

	<!-- 02:20 download -->
	<section class="turn" id="download" data-time="02:20" aria-labelledby="h-dl">
		<div class="who who-in"><span class="t">02:20</span>Download</div>
		<div class="body wide">
			<h2 id="h-dl">Get Better Voice</h2>
			<p style="margin-bottom:20px"><a class="btn btn-hero" href={download.url}>Download for Mac</a></p>
			<p class="dl-line">
				{#if download.version}Better Voice {download.version} ·
				{/if}{download.minMacOS} or later · Mac with Apple silicon · {download.size}
			</p>
			<ol class="steps">
				<li><span>Open the download and drag Better Voice into your Applications folder.</span></li>
				<li>
					<span
						>Say yes when your Mac asks to let Better Voice use the microphone and type for you
						(macOS calls this Accessibility). The first lets it hear you, the second lets it put
						your words where your cursor is. If you record calls, it also asks to hear your Mac's
						audio, so it can hear the other people.</span
					>
				</li>
				<li>
					<span
						>Let it download the speech model (about 570 MB, once). It does this while you finish
						setup. Then press your hotkey and start talking.</span
					>
				</li>
			</ol>
			<p class="small" style="margin-top:20px">
				Signed and notarized by Apple, so it opens without warnings, and it keeps itself up to date.
			</p>
		</div>
	</section>
</main>
