@Library('talium-shared-lib@v1.0.0') _

pipeline {
  agent any
  options { timestamps(); disableConcurrentBuilds(); buildDiscarder(logRotator(numToKeepStr: '10')) }
  environment {
    REGISTRY           = '361769596212.dkr.ecr.eu-west-2.amazonaws.com'
    IMAGE              = "${REGISTRY}/java-mysql-app"
    APP_DIR            = 'java-mysql-app'
    AWS_DEFAULT_REGION = 'eu-west-2'
  }
  stages {
    stage('CI-commit guard') {
      steps {
        script {
          if (isCiCommit()) {
            env.CI_SKIP = 'true'
            currentBuild.result = 'NOT_BUILT'
            currentBuild.description = 'Skipped: CI version commit'
          }
        }
      }
    }
    stage('Release') {
      when { expression { env.CI_SKIP != 'true' } }
      stages {
        stage('Version') {
          steps {
            script {
              env.VERSION = (env.BRANCH_NAME == 'main')
                ? bumpPatchVersion("${env.APP_DIR}/build.gradle")
                : "0.0.0-${env.BRANCH_NAME.replaceAll('[^A-Za-z0-9]', '-')}-${env.BUILD_NUMBER}"
              currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.VERSION}"
            }
          }
        }
        stage('Build & test') { steps { buildImage(dir: env.APP_DIR, image: env.IMAGE, tag: env.VERSION) } }
        stage('Scan')         { steps { scanImage(dir: env.APP_DIR, image: env.IMAGE, tag: env.VERSION) } }
        stage('Push') {
          when { branch 'main' }
          steps { pushToEcr(registry: env.REGISTRY, image: env.IMAGE, tag: env.VERSION) }
        }
        stage('Commit version') {
          when { branch 'main' }
          steps {
            commitVersion(file: "${env.APP_DIR}/build.gradle", version: env.VERSION,
                          credentialsId: 'github-ci-token',
                          repo: 'github.com/3nityGitHub/cloud-container-pipeline.git')
          }
        }
      }
    }
  }
  post {
    always { sh 'docker logout "$REGISTRY" || true; [ -n "$VERSION" ] && docker rmi "$IMAGE:$VERSION" || true' }
  }
}
