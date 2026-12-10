// Mock host (D82): replays recorded AX dumps and scripted patches so clients can run without a Mac.
plugins {
    alias(libs.plugins.kotlin.jvm)
    application
}

dependencies {
    implementation(project(":shared-core"))
}

application {
    mainClass = "dev.macland.mockhost.MainKt"
}

dependencies {
    testImplementation(kotlin("test"))
}

tasks.named<JavaExec>("run") {
    workingDir = rootProject.projectDir.parentFile   // so the default fixtures/ax resolves from the repo root
}
