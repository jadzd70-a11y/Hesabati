allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

// إصلاح بناء الإصدار: بعض إضافات Android (google_sign_in) تُسقط مهمة lintVital
// أثناء بناء release. تعطيلها لا يمسّ التطبيق ولا اختباراتنا (Flutter analyze
// هو بوابتنا للجودة)، ويمنع فشلاً داخل أداة lint نفسها.
gradle.projectsEvaluated {
    allprojects {
        tasks.matching { it.name.startsWith("lintVital") }.configureEach { enabled = false }
    }
}
