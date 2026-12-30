import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { ImageResponse } from "next/og";

export const alt = "Waveform: Spotify, YouTube Music and SoundCloud in one player for Windows.";
export const size = { width: 1200, height: 630 };
export const contentType = "image/png";

const dataUrl = (buf: Buffer, type: string) => `data:${type};base64,${buf.toString("base64")}`;

export default async function Image() {
  // Literal paths so the bundler can trace exactly these files.
  const [inter, iconPng, shotJpg] = await Promise.all([
    readFile(join(process.cwd(), "assets", "Inter-Medium.ttf")),
    readFile(join(process.cwd(), "public", "waveform", "icon.png")),
    readFile(join(process.cwd(), "assets", "og-shot.jpg")),
  ]);

  return new ImageResponse(
    (
      <div style={{ width: "100%", height: "100%", display: "flex", flexDirection: "column", alignItems: "center", background: "#161616", fontFamily: "Inter", color: "white", overflow: "hidden", paddingTop: 52 }}>
        <div style={{ display: "flex", alignItems: "center", gap: 14, fontSize: 30, flexShrink: 0 }}>
          <img src={dataUrl(iconPng, "image/png")} alt="" width={48} height={48} />
          Waveform
        </div>
        <div style={{ display: "flex", textAlign: "center", marginTop: 22, width: 900, fontSize: 58, lineHeight: 1.1, letterSpacing: -2, justifyContent: "center", flexShrink: 0 }}>
          Spotify, YouTube Music and SoundCloud in one player
        </div>
        <img src={dataUrl(shotJpg, "image/jpeg")} alt="" width={1000} height={563} style={{ marginTop: 40, flexShrink: 0, borderRadius: 18, border: "2px solid #2e2e2e" }} />
      </div>
    ),
    { ...size, fonts: [{ name: "Inter", data: inter, weight: 500, style: "normal" }] },
  );
}
