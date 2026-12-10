// Desktop simulator (D82): shared scene and input logic in a JVM window, mouse as head.
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.compose)
}

dependencies {
    implementation(project(":shared-ui"))
    implementation(compose.desktop.currentOs)
}

compose.desktop {
    application {
        mainClass = "dev.macland.sim.MainKt"
    }
}

tasks.register("printRuntimeClasspath") {
    val cp = sourceSets["main"].runtimeClasspath
    doLast { println(cp.asPath) }
}
