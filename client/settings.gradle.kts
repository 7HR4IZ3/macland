rootProject.name = "macland-client"

pluginManagement {
    repositories {
        gradlePluginPortal()
        mavenCentral()
        google()
    }
}

dependencyResolutionManagement {
    repositories {
        mavenCentral()
        google()
    }
}

include(
    ":shared-core",
    ":shared-ui",
    ":desktop-sim",
    ":mock-host",
)
// Android app (v1.1) and the iOS Xcode app live in android/ and ios/; see their READMEs.
