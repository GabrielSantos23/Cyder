import type { ReactNode } from "react";
import { ArrowRight, Check, Download, Plus } from "lucide-react";
import { BrandIcon, type Brand } from "@/components/sites/waveform/BrandIcon";
import { FlowSurface } from "@/components/sites/waveform/FlowSurface";
import { SiteData } from "@/components/sites/waveform/SiteData";
import { SourcePicker } from "@/components/sites/waveform/SourcePicker";

const REPO_URL = "https://github.com/GabrielSantos23/Waveform";
const RELEASES_URL = `${REPO_URL}/releases`;
// GitHub redirects /latest/download/<asset> to the current release. The file keeps the app's old name.
const WINDOWS_URL = `${RELEASES_URL}/latest/download/cyder.exe`;
const IMG = "/waveform";

const wrap = "mx-auto w-full max-w-[75rem] px-4 sm:px-6";
const section = `${wrap} pt-32 sm:pt-48`;
const button = "inline-flex h-11 items-center justify-center gap-2 rounded-full px-5 text-base font-semibold whitespace-nowrap transition-[filter,background-color] duration-150";
const primary = `${button} bg-linear-to-b from-[#ff9a5c] to-[#ff6604] text-[#1c0a00] shadow-[inset_0_0_0_1px_#c94f00,inset_0_2px_0_rgb(255_255_255/0.35)] hover:brightness-110`;
const secondary = `${button} bg-[#262626] text-white shadow-[inset_0_0_0_1px_#353535] hover:bg-[#303030]`;
const textLink = "inline-flex min-h-11 items-center gap-2 font-medium text-ember hover:underline underline-offset-4";

const nav = [
  ["Sources", "#sources"],
  ["Features", "#features"],
  ["What's new", "#changelog"],
  ["Download", "#download"],
  ["FAQ", "#faq"],
];

const imports: { name: string; brand?: Brand }[] = [
  { name: "Spotify", brand: "spotify" },
  { name: "Apple Music", brand: "applemusic" },
  { name: "YouTube Music", brand: "youtubemusic" },
  { name: "SoundCloud", brand: "soundcloud" },
  { name: "VK Music", brand: "vk" },
  { name: "Yandex Music" },
];

const shot = "relative w-full rounded-xl shadow-[0_0_0_1px_#2e2e2e,0_24px_60px_rgb(0_0_0/0.5)]";
const features: { title: string; body: string; visual: ReactNode }[] = [
  {
    title: "Lyrics that follow the voice",
    body: "Each word lights up as it is sung. You can turn on a translation under every line.",
    visual: <img src={`${IMG}/lyrics.webp`} width={896} height={560} loading="lazy" alt="Something About Us by Daft Punk playing in Waveform, with the current lyric lit up word by word" className={shot} />,
  },
  {
    title: "Whole pages for artists",
    body: "See popular songs, the latest release and every album, then play or shuffle it all.",
    visual: <img src={`${IMG}/artist.webp`} width={1456} height={819} loading="lazy" alt="Daft Punk's artist page in Waveform, with popular tracks and albums" className={shot} />,
  },
  {
    title: "An equalizer for each song",
    body: "Start from six presets or drag three bands. Save it for all songs or only the one playing.",
    visual: <img src={`${IMG}/equalizer.webp`} width={520} height={588} loading="lazy" alt="Waveform's equalizer with the Rock preset selected" className={`${shot} mx-auto max-w-[26rem]`} />,
  },
  {
    title: "A mini player on top",
    body: "Shrink Waveform to a small window that stays above your work. Press Esc to go back.",
    visual: <img src={`${IMG}/mini.webp`} width={360} height={112} loading="lazy" alt="Waveform's mini player with cover art and playback controls" className={`${shot} mx-auto max-w-[22.5rem]`} />,
  },
  {
    title: "Dark or light, your call",
    body: "Flow Matrix is pure black. Flow Paper is warm and light. More themes are in Settings.",
    visual: <img src={`${IMG}/paper.webp`} width={1330} height={831} loading="lazy" alt="Waveform's home screen in the light Flow Paper theme" className={shot} />,
  },
];

// Newest first. Add a card when a release is worth telling people about.
const changelog = [
  ["v0.16.2", "Dec 29, 2026", "Add songs to your Spotify playlists"],
  ["v0.16.1", "Dec 25, 2026", "No more freeze when you switch playlists"],
  ["v0.16.0", "Dec 24, 2026", "Mini player, lyric translation and automatic playlists"],
  ["v0.15.7", "Dec 24, 2026", "Spotify songs play to the end again"],
];

const included = [
  "All five music sources",
  "Synced lyrics with translation",
  "Songs saved for offline listening",
  "Playlist import from six services",
  "Keyboard shortcuts that work in any app",
  "Updates that install themselves",
];

const faqs = [
  ["Is Waveform the same app as Cyder?", "Yes. Cyder is now called Waveform. If you already have Cyder, it updates to Waveform by itself. The download is still named cyder.exe."],
  ["Is it free?", "Yes. Waveform is free and open source under the MIT license, so you can read the code and change it."],
  ["Do I need Spotify Premium?", "Only to play from Spotify. You sign in, then paste a key you create on Spotify's site with a Premium account. YouTube Music, SoundCloud, Bandcamp and your own files work without it."],
  ["Does the equalizer work with Spotify?", "No. When Waveform plays through your Spotify Premium account, the equalizer and crossfade are off. They work with the other sources."],
  ["How do I bring my playlists?", "Copy the playlist's link and paste it in Waveform. It takes public playlists from Spotify, Apple Music, YouTube Music, SoundCloud, VK Music and Yandex Music."],
  ["Is it made by Spotify, Google or Apple?", "No. Waveform is an independent app. A change on one of those services can affect it until the next update."],
  ["Does it run on Mac or Linux?", "No. Waveform is for Windows only today."],
];

function Heading({ id, eyebrow, title, children }: { id: string; eyebrow: string; title: string; children: ReactNode }) {
  return (
    <div>
      <p className="inline-block border-b border-ember pb-0.5 text-sm font-medium text-ember">{eyebrow}</p>
      <h2 id={id} className="mt-3 text-[clamp(2rem,4vw,2.75rem)] leading-[1.12] font-semibold tracking-[-0.025em] text-balance">
        {title}
      </h2>
      <p className="mt-3 max-w-2xl text-lg text-soft">{children}</p>
    </div>
  );
}

function Actions() {
  return (
    <div className="flex flex-wrap justify-center gap-3">
      <a href={WINDOWS_URL} className={primary}>
        <Download className="size-5" aria-hidden="true" />
        Download for Windows
      </a>
      <a href={REPO_URL} rel="noopener" className={secondary}>
        <BrandIcon name="github" className="size-5" />
        View on GitHub
      </a>
    </div>
  );
}

export default function Page() {
  return (
    <>
      <SiteData />
      <a href="#main" className="sr-only focus:not-sr-only focus:fixed focus:top-3 focus:left-3 focus:z-50 focus:rounded-full focus:bg-ember focus:px-4 focus:py-2 focus:text-black">
        Skip to content
      </a>

      <header className={`${wrap} relative z-10 flex h-16 items-center justify-between gap-6`}>
        <a href="#main" className="flex min-h-11 items-center gap-2.5 text-lg font-semibold">
          <img src={`${IMG}/icon.png`} alt="" width={28} height={28} className="size-7" />
          Waveform
        </a>
        <nav aria-label="Main" className="hidden gap-1 md:flex">
          {nav.map(([label, href]) => (
            <a key={href} href={href} className="flex min-h-11 items-center rounded-full px-3.5 text-base text-soft transition-colors hover:text-white">
              {label}
            </a>
          ))}
        </nav>
        <a href={WINDOWS_URL} className={primary}>
          Download
        </a>
      </header>

      <main id="main">
        <section aria-labelledby="hero-title" className="relative overflow-hidden pt-16 sm:pt-24">
          <div className={`${wrap} flex animate-rise flex-col items-center text-center`}>
            <a href={`${RELEASES_URL}/latest`} rel="noopener" className="flex min-h-11 items-center gap-2.5 text-sm">
              <span className="flex h-8 items-center gap-2.5 rounded-full bg-[#1c1c1c] px-3.5 shadow-[inset_0_0_0_1px_#2e2e2e]">
                <span data-version className="font-medium">{changelog[0][0]}</span>
                <span className="flex items-center gap-1 border-l border-line pl-2.5 text-soft">
                  What&apos;s new <ArrowRight className="size-3.5" aria-hidden="true" />
                </span>
              </span>
            </a>
            <h1 id="hero-title" className="mt-5 max-w-4xl text-[clamp(2.5rem,5.4vw,4rem)] leading-[1.06] font-semibold tracking-[-0.03em] text-balance">
              Spotify, YouTube Music and SoundCloud in one player
            </h1>
            <p className="mt-5 max-w-xl text-lg text-soft text-balance">
              Waveform is a free music app for Windows. Pick a source, press play, and read the lyrics as they are sung.
            </p>
            <div className="mt-9">
              <Actions />
            </div>
          </div>

          <div className={`${wrap} relative mt-16`}>
            <img
              src={`${IMG}/home.webp`}
              srcSet={`${IMG}/home-1100.webp 1100w, ${IMG}/home.webp 1920w`}
              sizes="(min-width: 1200px) 1152px, 100vw"
              width={1920}
              height={1080}
              fetchPriority="high"
              alt="Waveform's home screen, with mixes and playlists, the player at the bottom and the queue on the right"
              className="block h-auto w-full animate-rise rounded-2xl shadow-[0_0_0_1px_#2e2e2e,0_30px_80px_rgb(0_0_0/0.5)] [animation-delay:120ms]"
            />
          </div>

          {/* The heat map rises over the foot of the app window, like the one inside it. */}
          <div className="relative -mt-[12vw] pt-[18vw] pb-12 sm:pb-16 lg:-mt-36 lg:pt-72">
            <div aria-hidden="true" className="absolute inset-0 bg-linear-to-b from-transparent to-ink to-45%" />
            <FlowSurface variant="rise" />
            <div className={`${wrap} relative`}>
              <div className="rounded-3xl bg-ink/92 p-4 sm:p-6">
                <h2 className="text-center text-lg font-semibold">Bring your playlists with a link</h2>
                <ul className="mt-4 grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-6">
                  {imports.map(({ name, brand }) => (
                    <li key={name} className="flex h-16 items-center justify-center gap-2.5 rounded-xl bg-[#242424] px-2 text-sm font-medium whitespace-nowrap">
                      {brand && <BrandIcon name={brand} className="size-5 shrink-0" />}
                      {name}
                    </li>
                  ))}
                </ul>
              </div>
            </div>
          </div>
        </section>

        <section id="sources" aria-labelledby="sources-title" className={`${wrap} pt-20 sm:pt-28`}>
          <Heading id="sources-title" eyebrow="Sources" title="Five places to play from">
            Switch between them without opening another app.
          </Heading>
          <SourcePicker />
        </section>

        <section id="features" aria-labelledby="features-title" className={section}>
          <Heading id="features-title" eyebrow="Features" title="Made for listening on a PC">
            Read along, tune the sound and keep the player in reach.
          </Heading>
          <div className="mt-12 grid gap-6 sm:gap-10">
            {features.map(({ title, body, visual }, i) => (
              <article key={title} className={`grid rounded-[1.75rem] bg-tray p-3 ${i % 2 ? "lg:grid-cols-[2fr_1fr]" : "lg:grid-cols-[1fr_2fr]"}`}>
                <div className={`flex flex-col justify-center p-5 sm:p-7 ${i % 2 ? "lg:order-last" : ""}`}>
                  <h3 className="text-[1.375rem] leading-snug font-semibold tracking-[-0.015em] text-balance">{title}</h3>
                  <p className="mt-2 text-base text-soft">{body}</p>
                </div>
                <div className="relative grid min-h-64 items-center overflow-hidden rounded-[1rem] bg-black p-5 sm:min-h-[30rem] sm:p-10">
                  <FlowSurface variant="blob" cell={9} />
                  {visual}
                </div>
              </article>
            ))}
          </div>
        </section>

        <section id="changelog" aria-labelledby="changelog-title" className={section}>
          <Heading id="changelog-title" eyebrow="What's new" title="The latest releases">
            Waveform checks for updates and installs them for you.
          </Heading>
          <ul className="mt-10 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {changelog.map(([version, date, title]) => (
              <li key={version}>
                <a href={`${RELEASES_URL}/tag/${version}`} rel="noopener" className="flex h-full flex-col gap-1 rounded-2xl bg-tray p-5 transition-colors hover:bg-[#272727] sm:min-h-36">
                  <span className="flex justify-between gap-2 text-sm text-soft"><span>{date}</span><span>{version}</span></span>
                  <span className="font-medium">{title}</span>
                </a>
              </li>
            ))}
          </ul>
          <a href={RELEASES_URL} rel="noopener" className={`${textLink} mt-4`}>
            See every release <ArrowRight className="size-4" aria-hidden="true" />
          </a>
        </section>

        <section id="download" aria-labelledby="download-title" className={section}>
          <Heading id="download-title" eyebrow="Download" title="Free, with the code in the open">
            One file, ready to run on Windows.
          </Heading>
          <div className="mx-auto mt-12 max-w-md rounded-[1.75rem] bg-tray p-3">
            <div className="relative h-36 overflow-hidden rounded-[1rem] bg-black">
              <FlowSurface variant="rise" cell={8} />
            </div>
            <div className="p-4 sm:p-5">
              <h3 className="text-xl font-semibold">Waveform for Windows</h3>
              <p className="mt-3 flex items-baseline gap-2">
                <span className="text-4xl font-semibold tracking-[-0.03em]">$0</span>
                <span className="text-soft">MIT license</span>
              </p>
              <a href={WINDOWS_URL} className={`${primary} mt-5 w-full`}>
                <Download className="size-5" aria-hidden="true" />
                Download for Windows
              </a>
              <ul className="mt-6 grid gap-3">
                {included.map((item) => (
                  <li key={item} className="flex items-start gap-3">
                    <Check className="mt-1 size-4 shrink-0 text-ember" aria-hidden="true" />
                    {item}
                  </li>
                ))}
              </ul>
              <div className="mt-5 flex flex-wrap gap-x-6 border-t border-line pt-3 text-sm">
                <a data-file="setup" href={`${RELEASES_URL}/latest`} className={textLink}>
                  <span>Installer <span data-size="setup" className="text-soft" /></span>
                </a>
                <a data-file="portable" href={`${RELEASES_URL}/latest`} className={textLink}>
                  <span>Portable zip <span data-size="portable" className="text-soft" /></span>
                </a>
              </div>
            </div>
          </div>
        </section>

        <section id="faq" aria-labelledby="faq-title" className={`${section} grid gap-10 lg:grid-cols-[1fr_1.8fr]`}>
          <Heading id="faq-title" eyebrow="FAQ" title="Questions, answered">
            What to know before you install it.
          </Heading>
          <div className="grid content-start gap-2">
            {faqs.map(([q, a]) => (
              <details key={q} className="group rounded-2xl bg-tray">
                <summary className="flex min-h-14 cursor-pointer list-none items-center justify-between gap-4 rounded-2xl px-5 py-4 font-medium transition-colors hover:bg-[#272727] [&::-webkit-details-marker]:hidden">
                  {q}
                  <Plus className="size-4 shrink-0 text-soft transition-transform group-open:rotate-45" aria-hidden="true" />
                </summary>
                <p className="max-w-prose px-5 pt-1 pb-5 text-soft">{a}</p>
              </details>
            ))}
          </div>
        </section>

        <section aria-labelledby="cta-title" className="relative mt-32 overflow-hidden px-4 pt-32 pb-24 sm:mt-48 sm:px-6 sm:pt-44">
          <FlowSurface variant="fall" />
          <div className="relative mx-auto flex max-w-[72rem] flex-col items-center rounded-[1.75rem] bg-ink/95 px-4 py-16 text-center shadow-[0_0_0_1px_#2e2e2e] sm:py-20">
            <img src={`${IMG}/icon.png`} alt="" width={88} height={88} loading="lazy" className="size-22" />
            <h2 id="cta-title" className="mt-6 text-[clamp(1.75rem,3.4vw,2.25rem)] leading-tight font-semibold tracking-[-0.025em]">
              Play your first song today
            </h2>
            <p className="mt-3 mb-8 text-lg text-soft">Download Waveform, pick a source and press play.</p>
            <Actions />
          </div>
        </section>
      </main>

      <footer className={wrap}>
        <div className="flex flex-col justify-between gap-8 border-t border-line pt-10 md:flex-row">
          <p className="max-w-md text-soft">
            An independent app, not affiliated with Spotify, Google, SoundCloud, Bandcamp or Apple. Album art in the pictures belongs to its owners.
          </p>
          <nav aria-label="Project" className="flex flex-wrap gap-x-6">
            {[
              ["GitHub", REPO_URL],
              ["Releases", RELEASES_URL],
              ["Report a bug", `${REPO_URL}/issues`],
              ["MIT license", `${REPO_URL}/blob/main/LICENSE`],
            ].map(([label, href]) => (
              <a key={label} href={href} rel="noopener" className="flex min-h-11 items-center text-soft hover:text-white md:min-h-6 md:items-start">
                {label}
              </a>
            ))}
          </nav>
        </div>
        <p className="mt-8 text-sm text-soft">© 2026 Waveform</p>
        <div className="relative mt-10 mb-10 aspect-[6/1]">
          <FlowSurface variant="text" text="WAVEFORM" cell={6} />
        </div>
      </footer>
    </>
  );
}
