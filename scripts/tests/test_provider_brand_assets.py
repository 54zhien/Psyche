import json
import re
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "src/ios/Assets.xcassets"
VISUALS = ROOT / "src/ios/Views/Providers/ProviderInstancesView.swift"
ADD = ROOT / "src/ios/Views/Providers/AddProviderView.swift"
MANIFEST = ROOT / "branding/provider-logos/sources.json"
BRANDS = json.loads(MANIFEST.read_text(encoding="utf-8"))["brands"]


class ProviderBrandAssetsTests(unittest.TestCase):
    def test_every_brand_has_a_renderable_local_asset(self):
        for brand in BRANDS:
            with self.subTest(brand=brand):
                folder = ASSETS / f"ProviderBrand-{brand}.imageset"
                contents = json.loads((folder / "Contents.json").read_text(encoding="utf-8"))
                filename = contents["images"][0]["filename"]
                png = (folder / filename).read_bytes()
                self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
                self.assertEqual(int.from_bytes(png[16:20], "big"), 256)
                self.assertEqual(int.from_bytes(png[20:24], "big"), 256)
                svg = (ROOT / "branding/provider-logos" / f"{brand}.svg").read_text(encoding="utf-8")
                self.assertEqual(ET.fromstring(svg).tag, "{http://www.w3.org/2000/svg}svg")
                self.assertIsNotNone(ET.fromstring(svg).get("viewBox"))

    def test_provider_rows_and_configuration_use_brand_view(self):
        visuals = VISUALS.read_text(encoding="utf-8")
        add = ADD.read_text(encoding="utf-8")
        self.assertIn("struct ProviderBrandMark: View", visuals)
        self.assertIn("ProviderBrandMark(", add)
        self.assertIn("ProviderBrandMark(", visuals)
        self.assertIn("configureBrandHeader", add)

    def test_swift_brand_names_and_rendering_modes_match_manifest(self):
        visuals = VISUALS.read_text(encoding="utf-8")
        enum = visuals.split("enum ProviderBrand:", 1)[1].split("var isMonochrome", 1)[0]
        cases = set(re.findall(r"\b\w+\b", " ".join(
            line.split("case ", 1)[1] for line in enum.splitlines() if line.strip().startswith("case ")
        )))
        self.assertEqual(cases, set(BRANDS))
        mode = visuals.split("var isMonochrome", 1)[1].split("static func forType", 1)[0]
        templates = set(re.findall(r"\.(\w+)", mode.split("return true", 1)[0]))
        self.assertEqual(templates, {name for name, spec in BRANDS.items() if spec["template"]})

    def test_every_voice_template_has_a_brand(self):
        templates = (ROOT / "src/ios/Providers/Voice/VoiceProviderTemplate.swift").read_text(encoding="utf-8")
        ids = set(re.findall(r'VoiceProviderTemplate\(\s*id: "([^"]+)"', templates))
        visuals = VISUALS.read_text(encoding="utf-8")
        mapping = visuals.split("static func forVoiceTemplate", 1)[1].split("static func named", 1)[0]
        mapped_ids = set(re.findall(r'case "([^"]+)"', mapping))
        self.assertEqual(ids, mapped_ids)


if __name__ == "__main__":
    unittest.main()
