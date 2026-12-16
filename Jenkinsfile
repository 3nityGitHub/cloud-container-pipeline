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
          def msg = sh(script: 'git log -1 --pretty=%B', returnStdout: true).trim()
          if (msg.contains('[ci skip]')) {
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
              if (env.BRANCH_NAME == 'main') {
                env.VERSION = sh(script: "bash ${APP_DIR}/ci/bump-version.sh ${APP_DIR}/build.gradle",
                                 returnStdout: true).trim()
              } else {
                env.VERSION = "0.0.0-${env.BRANCH_NAME.replaceAll('[^A-Za-z0-9]', '-')}-${env.BUILD_NUMBER}"
              }
              currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.VERSION}"
            }
          }
        }
        stage('Build & test') {
          steps { dir(env.APP_DIR) { sh 'docker build --platform linux/amd64 -t "$IMAGE:$VERSION" .' } }
        }
        stage('Scan') {
          steps { dir(env.APP_DIR) { sh 'trivy image --scanners vuln --severity HIGH,CRITICAL --exit-code 1 "$IMAGE:$VERSION"' } }
        }
        stage('Push') {
          when { branch 'main' }
          steps {
            withCredentials([
              string(credentialsId: 'aws-ecr-access-key-id',     variable: 'AWS_ACCESS_KEY_ID'),
              string(credentialsId: 'aws-ecr-secret-access-key', variable: 'AWS_SECRET_ACCESS_KEY')
            ]) {
              sh '''
                aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRY"
                docker push "$IMAGE:$VERSION"
              '''
            }
          }
        }
        stage('Commit version') {
          when { branch 'main' }
          steps {
            withCredentials([usernamePassword(credentialsId: 'github-ci-token',
                             usernameVariable: 'GH_USER', passwordVariable: 'GH_TOKEN')]) {
              sh '''
                git config user.name  "jenkins-ci"
                git config user.email "jenkins-ci@users.noreply.github.com"
                git add "$APP_DIR/build.gradle"
                git commit -m "ci: release $VERSION [ci skip]"
                git push "https://$GH_USER:$GH_TOKEN@github.com/3nityGitHub/cloud-container-pipeline.git" HEAD:main
              '''
            }
          }
        }
      }
    }
  }
  post {
    always { sh 'docker logout "$REGISTRY" || true; [ -n "$VERSION" ] && docker rmi "$IMAGE:$VERSION" || true' }
  }
}
