#!/usr/bin/env python3
"""
Configures Flutter's generated Android app Gradle file (`build.gradle.kts` or `build.gradle`)
for Meeting Note AI:
  - Sets namespace & applicationId to `com.speechtext.app`
  - Sets minSdk = 24
  - Wires `android/key.properties` into `signingConfigs.release` (safely falling back to debug
    signing when `key.properties` is absent so CI never breaks before secrets are configured)
"""

import pathlib
import re
import sys


def patch_kts(path: pathlib.Path) -> None:
    text = path.read_text(encoding="utf-8")

    # 1. Ensure Properties/FileInputStream imports exist
    imports = "import java.io.FileInputStream\nimport java.util.Properties\n"
    if "java.util.Properties" not in text:
        text = imports + text

    # 2. Namespace, applicationId, minSdk
    text = text.replace("com.speechtext.speech_text_meeting", "com.speechtext.app")
    text = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24", text)

    # 3. Inject signingConfigs("release") loaded from android/key.properties
    signing_block = """    val keystorePropertiesFile = rootProject.file("key.properties")
    val keystoreProperties = Properties()
    if (keystorePropertiesFile.exists()) {
        keystoreProperties.load(FileInputStream(keystorePropertiesFile))
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {"""

    if 'create("release")' not in text:
        text = text.replace("    buildTypes {", signing_block, 1)

    text = text.replace(
        'signingConfig = signingConfigs.getByName("debug")',
        'signingConfig = if (keystorePropertiesFile.exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")',
    )

    path.write_text(text, encoding="utf-8")
    print(f"[ok] Patched Kotlin DSL: {path}")


def patch_groovy(path: pathlib.Path) -> None:
    text = path.read_text(encoding="utf-8")
    text = text.replace("com.speechtext.speech_text_meeting", "com.speechtext.app")
    text = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 24", text)
    text = re.sub(r"minSdk\s+flutter\.minSdkVersion", "minSdk 24", text)

    header = """def keystoreProperties = new Properties()
def keystorePropertiesFile = rootProject.file('key.properties')
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))
}
"""
    if "keystorePropertiesFile" not in text:
        text = header + "\n" + text

    signing_block = """    signingConfigs {
        release {
            if (keystorePropertiesFile.exists()) {
                keyAlias keystoreProperties['keyAlias']
                keyPassword keystoreProperties['keyPassword']
                storeFile file(keystoreProperties['storeFile'])
                storePassword keystoreProperties['storePassword']
            }
        }
    }

    buildTypes {"""

    if "signingConfigs {" not in text:
        text = text.replace("    buildTypes {", signing_block, 1)

    text = text.replace(
        "signingConfig signingConfigs.debug",
        "signingConfig keystorePropertiesFile.exists() ? signingConfigs.release : signingConfigs.debug",
    )

    path.write_text(text, encoding="utf-8")
    print(f"[ok] Patched Groovy Gradle: {path}")


def main() -> int:
    app_dir = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path("app")
    kts = app_dir / "android" / "app" / "build.gradle.kts"
    groovy = app_dir / "android" / "app" / "build.gradle"
    if kts.exists():
        patch_kts(kts)
        return 0
    if groovy.exists():
        patch_groovy(groovy)
        return 0
    print(f"Error: Neither {kts} nor {groovy} found.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
