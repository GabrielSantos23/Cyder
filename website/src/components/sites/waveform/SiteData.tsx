"use client";

import { useEffect } from "react";

type Release = { tag_name?: string; assets?: { name: string; size: number; browser_download_url: string }[] };

const all = (s: string) => document.querySelectorAll<HTMLElement>(s);

/* Fills in the latest release from GitHub: version, file links and sizes. Until then, links open the release page. */
export function SiteData() {
  useEffect(() => {
    fetch("https://api.github.com/repos/GabrielSantos23/Waveform/releases/latest")
      .then((r) => (r.ok ? (r.json() as Promise<Release>) : Promise.reject(r.status)))
      .then((rel) => {
        if (rel.tag_name) all("[data-version]").forEach((el) => (el.textContent = rel.tag_name!));
        const show = (kind: string, re: RegExp) => {
          const file = rel.assets?.find((a) => re.test(a.name));
          if (!file) return;
          all(`a[data-file="${kind}"]`).forEach((el) => ((el as HTMLAnchorElement).href = file.browser_download_url));
          all(`[data-size="${kind}"]`).forEach((el) => (el.textContent = `${Math.round(file.size / 1048576)} MB`));
        };
        // The files keep the app's old name, Cyder.
        show("setup", /^cyder-setup-.*\.exe$/i);
        show("portable", /^cyder-portable-.*\.zip$/i);
      })
      .catch(() => {});
  }, []);
  return null;
}
