"""Offline cross-checks for the published install and upgrade instructions."""
import re
from pathlib import Path
import unittest
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
GUIDES = [
    "README.md", "CHANGELOG.md", "docs/ADOPTION.md", "docs/SDK_REFERENCE.md",
    "AGENTS.md", "docs/OTTIMIZZAZIONI-CPP.md", "docs/design/README.md",
    "docs/design/guidelines.md", "docs/design/subtitles.md",
    "flutter_seekserve/README.md", "flutter_seekserve_app/README.md",
    "flutter_seekserve/example/README.md", "external/media_kit/README.md",
    "tests/android_visible/README.md", "tests/android_player/measurement.md",
    *sorted(str(path.relative_to(ROOT)) for path in (ROOT / "docs/benchmarks").glob("*.md")),
]


def markdown(file):
    return re.sub(r"^```.*?^```[ \t]*$", "", file.read_text(), flags=re.S | re.M)


def references(file):
    source = markdown(file)
    yield from re.findall(r"\]\(([^\s)]+)\)", source)
    yield from re.findall(r'<(?:a|img)\b[^>]*?\b(?:src|href)="([^"]+)"', source)


def fragments(file):
    text = markdown(file)
    result = set(re.findall(r'<a\b[^>]*?(?:name|id)="([^"]+)"', text))
    for title in re.findall(r"^#{1,6}\s+(.+)$", text, re.M):
        title = re.sub(r"\[([^]]+)\]\([^)]+\)", r"\1", title)
        base = re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-")
        slug = base
        n = 0
        while slug in result:
            n += 1
            slug = f"{base}-{n}"
        result.add(slug)
    return result


class ReleaseGuide(unittest.TestCase):
    def test_player_guidance_follows_the_production_controls(self):
        guide = "docs/design/guidelines.md"
        for index in ("AGENTS.md", "README.md", "docs/design/README.md"):
            file = ROOT / index
            with self.subTest(entry=index):
                targets = {(file.parent / urlsplit(s).path).resolve()
                           for s in references(file) if not urlsplit(s).scheme}
                self.assertIn(ROOT / guide, targets)
        instructions = (ROOT / "AGENTS.md").read_text()
        for test in ("player_paint_test.dart", "player_scene_test.dart", "player_overlay_test.dart"):
            self.assertIn(test, instructions)
            self.assertTrue((ROOT / "flutter_seekserve_ui/test" / test).is_file())

    def test_links_and_images_in_the_checkout(self):
        cache = {}
        for guide in GUIDES:
            file = ROOT / guide
            for reference in references(file):
                url = urlsplit(reference)
                if url.scheme or url.netloc:
                    continue
                with self.subTest(guide=guide, link=reference):
                    path = (file.parent / unquote(url.path)).resolve() if url.path else file
                    self.assertTrue(path.is_relative_to(ROOT), reference)
                    self.assertTrue(path.exists(), reference)
                    if url.fragment and path.suffix == ".md":
                        if path not in cache:
                            cache[path] = fragments(path)
                        self.assertIn(unquote(url.fragment), cache[path])

    def test_copyable_flutter_git_dependencies_share_the_engine_release(self):
        version = re.search(r"project\(SeekServe VERSION (\S+)", (ROOT / "CMakeLists.txt").read_text())[1]
        package_doc = (ROOT / "docs/benchmarks/consumers.md").read_text()
        block = re.search(r"```yaml\n(.*?)\n```", package_doc, re.S)[1]
        packages = re.findall(
            r"^  (\w+):\n    git:\n      url: (\S+)\n      ref: (\S+)\n      path: (\S+)",
            block, re.M)
        self.assertEqual({name for name, *_ in packages}, {
            "flutter_seekserve", "flutter_seekserve_ui", "media_kit", "media_kit_libs_android_video"})
        tag = "v" + version
        self.assertIn(f'"refs/tags/{tag}^{{}}"', package_doc)
        self.assertIn('text.count("FULL_COMMIT_SHA") != 4', package_doc)
        for name, url, pin, package in packages:
            with self.subTest(package=name):
                self.assertEqual(url, "https://github.com/mapo80/seekserve.git")
                self.assertEqual(pin, "FULL_COMMIT_SHA")
                manifest = (ROOT / package / "pubspec.yaml").read_text()
                self.assertIn("name: " + name + "\n", manifest)
                if name.startswith("flutter_seekserve"):
                    self.assertIn("version: " + version + "\n", manifest)
                for guide in ("README.md", "docs/ADOPTION.md"):
                    text = (ROOT / guide).read_text()
                    self.assertIn(f"git clone --branch {tag} --recurse-submodules {url}", text)
                    self.assertIn(f'rev-list -n 1 {tag}', text)
                    self.assertIn("FULL_COMMIT_SHA", text)
                    self.assertNotIn(f"Use `{tag}` for every dependency", text)


if __name__ == "__main__":
    unittest.main()
