pipeline {
  agent any
  options {
    timestamps()
    disableConcurrentBuilds()
    buildDiscarder(logRotator(numToKeepStr: '10'))
  }
  environment {
    REGISTRY           = '361769596212.dkr.ecr.eu-west-2.amazonaws.com'
    IMAGE              = "${REGISTRY}/java-mysql-app"
    TAG                = "ci-${BUILD_NUMBER}"
    AWS_DEFAULT_REGION = 'eu-west-2'
  }
  stages {
    stage('Checkout') {
      steps { checkout scm }
    }
    stage('Build & test') {
      steps {
        dir('java-mysql-app') {
          sh 'docker build --platform linux/amd64 -t "$IMAGE:$TAG" .'
        }
      }
    }
    stage('Scan') {
      steps {
        dir('java-mysql-app') {
          sh 'trivy image --scanners vuln --severity HIGH,CRITICAL --exit-code 1 "$IMAGE:$TAG"'
        }
      }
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
            docker push "$IMAGE:$TAG"
          '''
        }
      }
    }
  }
  post {
    always  { sh 'docker logout "$REGISTRY" || true; docker rmi "$IMAGE:$TAG" || true' }
    success { echo "Pushed ${IMAGE}:${TAG}" }
    failure { echo 'Pipeline failed - check the red stage' }
  }
}
