import json
import unittest
import xml.etree.ElementTree as ET
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE_DIR = ROOT / "site"


class SemanticHTMLInspector(HTMLParser):
    def __init__(self):
        super().__init__()
        self.headings = []
        self.images = []
        self.details_names = []
        self.scroll_progress_attrs = None
        self.meta_tags = []
        self.link_tags = []
        self.in_json_ld = False
        self.json_ld_blocks = []
        self._current_json_ld = []

    def handle_starttag(self, tag, attrs):
        attr_dict = dict(attrs)
        if tag in {"h1", "h2", "h3", "h4", "h5", "h6"}:
            self.headings.append(int(tag[1]))
        elif tag == "img":
            self.images.append(attr_dict)
        elif tag == "details":
            self.details_names.append(attr_dict.get("name"))
        elif tag == "div" and attr_dict.get("id") == "scroll-progress":
            self.scroll_progress_attrs = attr_dict
        elif tag == "meta":
            self.meta_tags.append(attr_dict)
        elif tag == "link":
            self.link_tags.append(attr_dict)
        elif tag == "script" and attr_dict.get("type") == "application/ld+json":
            self.in_json_ld = True
            self._current_json_ld = []

    def handle_endtag(self, tag):
        if tag == "script" and self.in_json_ld:
            self.in_json_ld = False
            self.json_ld_blocks.append("".join(self._current_json_ld).strip())

    def handle_data(self, data):
        if self.in_json_ld:
            self._current_json_ld.append(data)


class VoiceHelperSiteTests(unittest.TestCase):
    def test_site_files_exist(self):
        required = [
            SITE_DIR / "index.html",
            SITE_DIR / "css" / "styles.css",
            SITE_DIR / "js" / "app.js",
            SITE_DIR / "js" / "scene3d.js",
            SITE_DIR / "js" / "i18n.js",
            SITE_DIR / "vendor" / "three.module.min.js",
            SITE_DIR / "robots.txt",
            SITE_DIR / "sitemap.xml",
            SITE_DIR / "site.webmanifest",
            SITE_DIR / "assets" / "favicon.svg",
            SITE_DIR / "assets" / "og-cover.svg",
            SITE_DIR / "assets" / "icon-192.png",
            SITE_DIR / "assets" / "icon-512.png",
        ]
        for path in required:
            self.assertTrue(path.is_file(), f"Missing required site file: {path}")

    def test_html_semantics_and_seo_metadata(self):
        html_text = (SITE_DIR / "index.html").read_text(encoding="utf-8")
        self.assertTrue(html_text.startswith("<!DOCTYPE html>"))

        inspector = SemanticHTMLInspector()
        inspector.feed(html_text)

        # Single H1 and non-skipping heading hierarchy
        h1_count = sum(1 for level in inspector.headings if level == 1)
        self.assertEqual(h1_count, 1, "Page must have exactly one <h1>")
        for prev, curr in zip(inspector.headings, inspector.headings[1:]):
            self.assertLessEqual(
                curr - prev,
                1,
                f"Heading hierarchy skipped from h{prev} to h{curr}",
            )

        # Scroll progress bar must have aria-hidden="true"
        self.assertIsNotNone(inspector.scroll_progress_attrs)
        self.assertEqual(inspector.scroll_progress_attrs.get("aria-hidden"), "true")

        # All images must declare width, height, and alt
        self.assertGreaterEqual(len(inspector.images), 2)
        for img in inspector.images:
            self.assertIn("width", img)
            self.assertIn("height", img)
            self.assertIn("alt", img)

        # Exclusive accordion FAQ uses <details name="faq">
        self.assertGreaterEqual(len(inspector.details_names), 5)
        for name in inspector.details_names:
            self.assertEqual(name, "faq")

        # Canonical & hreflang links
        rels = [link.get("rel") for link in inspector.link_tags]
        self.assertIn("canonical", rels)
        hreflangs = {
            link.get("hreflang")
            for link in inspector.link_tags
            if link.get("rel") == "alternate"
        }
        self.assertEqual(hreflangs, {"ru", "en", "x-default"})

        # JSON-LD structured data validation
        self.assertEqual(len(inspector.json_ld_blocks), 1)
        ld_data = json.loads(inspector.json_ld_blocks[0])
        self.assertEqual(ld_data.get("@context"), "https://schema.org")
        graph_types = {item.get("@type") for item in ld_data.get("@graph", [])}
        self.assertIn("SoftwareApplication", graph_types)
        self.assertIn("FAQPage", graph_types)
        self.assertIn("WebSite", graph_types)

    def test_modern_web_guidance_css_and_threejs_lifecycle(self):
        css_text = (SITE_DIR / "css" / "styles.css").read_text(encoding="utf-8")
        self.assertIn("content-visibility: auto", css_text)
        self.assertIn("contain-intrinsic-size:", css_text)
        self.assertIn("prefers-reduced-motion: reduce", css_text)
        self.assertIn("animation-timeline: scroll", css_text)
        self.assertIn("timeline-scope:", css_text)

        scene_js = (SITE_DIR / "js" / "scene3d.js").read_text(encoding="utf-8")
        self.assertIn("THREE.WebGLRenderer", scene_js)
        self.assertIn("contentvisibilityautostatechange", scene_js)
        self.assertIn("prefers-reduced-motion: reduce", scene_js)

    def test_sitemap_and_manifest_valid(self):
        manifest = json.loads((SITE_DIR / "site.webmanifest").read_text(encoding="utf-8"))
        self.assertEqual(manifest["short_name"], "VoiceHelper")
        self.assertGreaterEqual(len(manifest["icons"]), 3)

        tree = ET.fromstring((SITE_DIR / "sitemap.xml").read_text(encoding="utf-8"))
        self.assertTrue(tree.tag.endswith("urlset"))


if __name__ == "__main__":
    unittest.main()
