// shared-core: pure Kotlin, no UI (D98). Protocol, session, model, scene, input, platform ports.
plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.wire)
}

kotlin {
    jvm()
    iosArm64()
    iosSimulatorArm64()

    sourceSets {
        commonMain.dependencies {
            api(libs.wire.runtime)
            implementation(libs.kotlinx.coroutines.core)
        }
        commonTest.dependencies {
            implementation(kotlin("test"))
        }
    }
}

// Generated protocol classes (dev.macland.proto.v1) from the shared schemas (D102).
wire {
    sourcePath {
        srcDir("../../proto")
    }
    kotlin {}
}
