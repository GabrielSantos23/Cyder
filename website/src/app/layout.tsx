import type { Metadata, Viewport } from "next";
import { Onest } from "next/font/google";
import "./globals.css";

// The typeface the app itself uses.
const onest = Onest({ subsets: ["latin"], variable: "--font-onest" });

export const metadata: Metadata = {
  title: "Waveform: Spotify, YouTube Music and SoundCloud in one Windows player",
  description:
    "Waveform (formerly Cyder) is a free, open-source music player for Windows. Play from Spotify, YouTube Music, SoundCloud, Bandcamp and your own files, with word-by-word synced lyrics.",
  robots: { index: true, follow: true },
  icons: { icon: "/waveform/favicon-32.png", apple: "/waveform/icon.png" },
};

export const viewport: Viewport = {
  themeColor: "#161616",
  colorScheme: "dark",
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en" className={`${onest.variable} h-full antialiased`}>
      <body className="overflow-x-clip bg-ink text-white">{children}</body>
    </html>
  );
}
