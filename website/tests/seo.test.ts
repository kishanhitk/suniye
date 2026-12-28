import { describe, expect, test } from "bun:test";
import { buildSitemapXml, softwareApplicationSchema, jsonLdString } from "../src/lib/seo";
import { SITE_URL, SITE_PAGES } from "../src/lib/site";

describe("sitemap", () => {
  test("lists every public page as an absolute URL", () => {
    const xml = buildSitemapXml();
    expect(xml).toStartWith('<?xml version="1.0" encoding="UTF-8"?>');
    expect(xml).toContain('<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">');
    for (const { path } of SITE_PAGES) {
      expect(xml).toContain(`<loc>${new URL(path, SITE_URL).toString()}</loc>`);
    }
  });

  test("covers the home, iPhone, trust, blog, changelog, and privacy pages", () => {
    expect(SITE_PAGES.map((p) => p.path)).toEqual(["/", "/iphone", "/about", "/contact", "/blogs", "/changelog", "/privacy"]);
  });

  test("emits one <url> entry per page plus each extra entry, dating only the extras", () => {
    const xml = buildSitemapXml([{ path: "/blogs/post", lastmod: new Date("2026-08-17T00:00:00Z") }]);
    expect(xml.match(/<url>/g)?.length).toBe(SITE_PAGES.length + 1);
    expect(xml.match(/<lastmod>/g)?.length).toBe(1);
    expect(xml).toContain("<loc>https://suniye.app/blogs/post</loc>\n    <lastmod>2026-08-17</lastmod>");
  });
});

describe("softwareApplicationSchema", () => {
  test("describes Suniye as a free macOS app", () => {
    const schema = softwareApplicationSchema();
    expect(schema["@context"]).toBe("https://schema.org");
    expect(schema["@type"]).toBe("SoftwareApplication");
    expect(schema.name).toBe("Suniye");
    expect(schema.operatingSystem).toBe("macOS");
    expect(schema.offers).toEqual({ "@type": "Offer", price: "0", priceCurrency: "USD" });
    expect(schema.url).toBe(SITE_URL);
    expect(schema.downloadUrl).toContain("Suniye.dmg");
  });
});

describe("jsonLdString", () => {
  test("escapes < so answers cannot close the script tag", () => {
    const out = jsonLdString({ a: "</script><img src=x>" });
    expect(out).not.toContain("</script>");
    expect(out).toContain("\\u003c/script>");
    expect(JSON.parse(out)).toEqual({ a: "</script><img src=x>" });
  });
});

