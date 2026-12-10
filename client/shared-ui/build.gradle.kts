// shared-ui: Compose Multiplatform panels, system UI, Home, Cinema (D98).
// Exports the single iOS framework, MACLandShared, which includes shared-core.
plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.compose)
}

kotlin {
    jvm()
    listOf(iosArm64(), iosSimulatorArm64()).forEach { target ->
        target.binaries.framework {
            baseName = "MACLandShared"
            isStatic = true
            export(project(":shared-core"))
        }
    }

    sourceSets {
        commonMain.dependencies {
            api(project(":shared-core"))
            implementation(libs.compose.runtime)
            implementation(libs.compose.foundation)
            implementation(libs.compose.ui)
        }
    }
}
