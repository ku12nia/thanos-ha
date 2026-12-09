# ==============================================================================
# Script: install.ps1 (FINAL - ENV-SYNCED, ANTI-STUCK & TIMESTAMPED LOGS)
# Deskripsi: Automasi Setup Lab Prometheus + Thanos + MinIO + Grafana + Argo CD
# Target: Docker Desktop Built-in Kubernetes
# ==============================================================================

$ErrorActionPreference = "Stop"
$ProjectRoot = $PSScriptRoot
$EnvFile = Join-Path $ProjectRoot ".env"
$ManifestsDir = Join-Path $ProjectRoot "manifests"

function Write-Phase {
    param([string]$Message)
    Write-Host "`n==================================================================" -ForegroundColor Cyan
    Write-Host " $Message" -ForegroundColor Cyan
    Write-Host "==================================================================" -ForegroundColor Cyan
}

function Write-Log {
    param (
        [Parameter(Mandatory=$true)]
        [string]$Message,
        [System.ConsoleColor]$ForegroundColor = [System.ConsoleColor]::White
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Write-Host "[$timestamp] $Message" -ForegroundColor $ForegroundColor
}

function Assert-KubeApiHealthy {
    param([int]$MaxAttempts = 12, [int]$DelaySeconds = 5)
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $null = cmd /c "kubectl --request-timeout=10s get --raw=/readyz 2>nul"
        if ($LASTEXITCODE -eq 0) {
            return $true
        }
        Write-Log "[WARN] Menunggu Kubernetes API server merespons ($attempt/$MaxAttempts)..." -ForegroundColor Yellow
        Start-Sleep -Seconds $DelaySeconds
    }
    return $false
}

# ==============================================================================
# PHASE 0: Load .env & Validasi Prasyarat Tools
# ==============================================================================
Write-Phase "PHASE 0: Load Konfigurasi .env & Validasi CLI"

if (-Not (Test-Path $EnvFile)) {
    throw "File .env tidak ditemukan di $EnvFile. Pastikan file .env sudah dibuat."
}

Get-Content $EnvFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -and -not $line.StartsWith("#") -and ($line -match '^[A-Za-z_][A-Za-z0-9_]*=(.*)$')) {
        $parts = $line -split "=", 2
        if ($parts.Length -eq 2) {
            $cleanVal = $parts[1].Trim().Trim('"').Trim("'")
            [Environment]::SetEnvironmentVariable($parts[0].Trim(), $cleanVal, "Process")
        }
    }
}

# Normalisasi & Fallback Variabel .env (mendukung alias pendek maupun panjang)
if ([string]::IsNullOrWhiteSpace($env:KUBE_CONTEXT))                 { $env:KUBE_CONTEXT = "docker-desktop" }
if ([string]::IsNullOrWhiteSpace($env:NAMESPACE))                    { $env:NAMESPACE = "monitoring" }

if ([string]::IsNullOrWhiteSpace($env:HOST_ARGOCD))                  { $env:HOST_ARGOCD = "argocd.local" }
if ([string]::IsNullOrWhiteSpace($env:HOST_GRAFANA))                 { $env:HOST_GRAFANA = "grafana.local" }
if ([string]::IsNullOrWhiteSpace($env:HOST_THANOS))                  { $env:HOST_THANOS = "thanos.local" }
if ([string]::IsNullOrWhiteSpace($env:HOST_MINIO))                   { $env:HOST_MINIO = "minio.local" }

if ([string]::IsNullOrWhiteSpace($env:ARGOCD_PASSWORD)) {
    throw "Variabel 'ARGOCD_PASSWORD' wajib diisi di file .env."
}
if ([string]::IsNullOrWhiteSpace($env:MINIO_ROOT_PASSWORD)) {
    throw "Variabel 'MINIO_ROOT_PASSWORD' wajib diisi di file .env."
}
if ([string]::IsNullOrWhiteSpace($env:GRAFANA_PASSWORD)) {
    throw "Variabel 'GRAFANA_PASSWORD' wajib diisi di file .env."
}

if ([string]::IsNullOrWhiteSpace($env:RELEASE_MINIO))                { $env:RELEASE_MINIO = "minio" }
if ([string]::IsNullOrWhiteSpace($env:MINIO_ROOT_USER))              { $env:MINIO_ROOT_USER = "admin" }
if ([string]::IsNullOrWhiteSpace($env:MINIO_BUCKET))                 { $env:MINIO_BUCKET = "thanos-data" }
if ([string]::IsNullOrWhiteSpace($env:MINIO_IMAGE))                  { $env:MINIO_IMAGE = "pgsty/minio:latest" }
if ([string]::IsNullOrWhiteSpace($env:MINIO_CLI_IMAGE))              { $env:MINIO_CLI_IMAGE = "amazon/aws-cli:latest" }
if ([string]::IsNullOrWhiteSpace($env:MINIO_MEM_REQUEST))            { $env:MINIO_MEM_REQUEST = "256Mi" }
if ([string]::IsNullOrWhiteSpace($env:MINIO_MEM_LIMIT))              { $env:MINIO_MEM_LIMIT = "512Mi" }

if ([string]::IsNullOrWhiteSpace($env:RELEASE_PROM))                 { $env:RELEASE_PROM = "kube-prom" }
if ([string]::IsNullOrWhiteSpace($env:PROM_REPLICAS))                { $env:PROM_REPLICAS = "1" }
if ([string]::IsNullOrWhiteSpace($env:PROM_RETENTION))               { $env:PROM_RETENTION = "2h" }
if ([string]::IsNullOrWhiteSpace($env:PROM_CPU_REQUEST)) {
    $env:PROM_CPU_REQUEST = if ($env:PROM_CPU_REQ) { $env:PROM_CPU_REQ } else { "200m" }
}
if ([string]::IsNullOrWhiteSpace($env:PROM_MEM_REQUEST)) {
    $env:PROM_MEM_REQUEST = if ($env:PROM_MEM_REQ) { $env:PROM_MEM_REQ } else { "512Mi" }
}
if ([string]::IsNullOrWhiteSpace($env:PROM_CPU_LIMIT)) {
    $env:PROM_CPU_LIMIT = if ($env:PROM_CPU_LIM) { $env:PROM_CPU_LIM } else { "1000m" }
}
if ([string]::IsNullOrWhiteSpace($env:PROM_MEM_LIMIT)) {
    $env:PROM_MEM_LIMIT = if ($env:PROM_MEM_LIM) { $env:PROM_MEM_LIM } else { "1536Mi" }
}

if ([string]::IsNullOrWhiteSpace($env:RELEASE_THANOS))               { $env:RELEASE_THANOS = "thanos" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_IMAGE_REGISTRY))        { $env:THANOS_IMAGE_REGISTRY = "quay.io" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_IMAGE_REPO))            { $env:THANOS_IMAGE_REPO = "thanos/thanos" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_IMAGE_TAG))             { $env:THANOS_IMAGE_TAG = "v0.37.2" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_STORE_PERSISTENCE))     { $env:THANOS_STORE_PERSISTENCE = "false" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_COMPACTOR_PERSISTENCE)) { $env:THANOS_COMPACTOR_PERSISTENCE = "false" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_QUERY_MEM_REQUEST))     { $env:THANOS_QUERY_MEM_REQUEST = "128Mi" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_QUERY_MEM_LIMIT))       { $env:THANOS_QUERY_MEM_LIMIT = "256Mi" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_STORE_MEM_REQUEST))     { $env:THANOS_STORE_MEM_REQUEST = "512Mi" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_STORE_MEM_LIMIT))       { $env:THANOS_STORE_MEM_LIMIT = "1Gi" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_COMPACTOR_MEM_REQUEST)) { $env:THANOS_COMPACTOR_MEM_REQUEST = "128Mi" }
if ([string]::IsNullOrWhiteSpace($env:THANOS_COMPACTOR_MEM_LIMIT))   { $env:THANOS_COMPACTOR_MEM_LIMIT = "256Mi" }

Write-Log "[OK] Variabel dari .env berhasil dimuat dan dinormalisasi." -ForegroundColor Green

$RequiredTools = @("docker", "kubectl", "helm")
foreach ($tool in $RequiredTools) {
    if (-Not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "Tool '$tool' tidak ditemukan di PATH. Harap install terlebih dahulu."
    }
}

docker info > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "Docker Desktop belum berjalan. Silakan jalankan Docker Desktop terlebih dahulu."
}
Write-Log "[OK] Docker Engine dan CLI (docker, kubectl, helm) siap." -ForegroundColor Green

# ==============================================================================
# PHASE 1: Validasi Cluster & Namespace
# ==============================================================================
Write-Phase "PHASE 1: Validasi Cluster ($env:KUBE_CONTEXT) & Namespace"

kubectl config use-context $env:KUBE_CONTEXT | Out-Null
if (-Not (Assert-KubeApiHealthy)) {
    throw "Kubernetes di Docker Desktop belum aktif atau API server tidak merespons."
}

foreach ($ns in @("ingress-nginx", $env:NAMESPACE, "argocd")) {
    kubectl create namespace $ns --dry-run=client -o yaml | kubectl apply -f - | Out-Null
}
Write-Log "[OK] Cluster '$env:KUBE_CONTEXT', namespace 'ingress-nginx', '$env:NAMESPACE', dan 'argocd' siap." -ForegroundColor Green

# ==============================================================================
# PHASE 2: Generate Manifests & Values YAML
# ==============================================================================
Write-Phase "PHASE 2: Generate Manifest YAML & Helm Values"

if (-Not (Test-Path $ManifestsDir)) {
    New-Item -ItemType Directory -Path $ManifestsDir | Out-Null
}

# 1. Manifest MinIO (Deployment, Service & Bucket Init Job)
$MinioManifestPath = Join-Path $ManifestsDir "minio-stack.yaml"
$MinioManifestContent = @"
apiVersion: apps/v1
kind: Deployment
metadata:
  name: $env:RELEASE_MINIO
  namespace: $env:NAMESPACE
spec:
  selector:
    matchLabels:
      app: $env:RELEASE_MINIO
  strategy:
    type: Recreate
  template:
    metadata:
      labels:
        app: $env:RELEASE_MINIO
    spec:
      containers:
        - name: minio
          image: $env:MINIO_IMAGE
          args:
            - server
            - /data
            - --console-address
            - ":9001"
          env:
            - name: MINIO_ROOT_USER
              value: "$env:MINIO_ROOT_USER"
            - name: MINIO_ROOT_PASSWORD
              value: "$env:MINIO_ROOT_PASSWORD"
            - name: MINIO_BROWSER_REDIRECT_URL
              value: "http://$env:HOST_MINIO"
          ports:
            - containerPort: 9000
              name: api
            - containerPort: 9001
              name: console
---
apiVersion: v1
kind: Service
metadata:
  name: $env:RELEASE_MINIO
  namespace: $env:NAMESPACE
spec:
  selector:
    app: $env:RELEASE_MINIO
  ports:
    - name: api
      port: 9000
      targetPort: 9000
    - name: console
      port: 9001
      targetPort: 9001
---
apiVersion: batch/v1
kind: Job
metadata:
  name: minio-create-bucket
  namespace: $env:NAMESPACE
spec:
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: mc
          image: $env:MINIO_CLI_IMAGE
          env:
            - name: AWS_ACCESS_KEY_ID
              value: "$env:MINIO_ROOT_USER"
            - name: AWS_SECRET_ACCESS_KEY
              value: "$env:MINIO_ROOT_PASSWORD"
            - name: AWS_DEFAULT_REGION
              value: "us-east-1"
          command:
            - /bin/sh
            - -c
            - |
              until aws --endpoint-url http://$env:RELEASE_MINIO`:9000 s3 ls; do sleep 2; done;
              aws --endpoint-url http://$env:RELEASE_MINIO`:9000 s3 mb s3://$env:MINIO_BUCKET || true;
"@
Set-Content -Path $MinioManifestPath -Value $MinioManifestContent -Encoding UTF8

# 2. Secret Object Storage untuk Thanos
$ObjstoreSecretPath = Join-Path $ManifestsDir "thanos-objstore-secret.yaml"
$ObjstoreSecretContent = @"
apiVersion: v1
kind: Secret
metadata:
  name: thanos-objstore-config
  namespace: $env:NAMESPACE
type: Opaque
stringData:
  objstore.yml: |
    type: S3
    config:
      bucket: "$env:MINIO_BUCKET"
      endpoint: "$env:RELEASE_MINIO.$env:NAMESPACE.svc.cluster.local:9000"
      access_key: "$env:MINIO_ROOT_USER"
      secret_key: "$env:MINIO_ROOT_PASSWORD"
      insecure: true
"@
Set-Content -Path $ObjstoreSecretPath -Value $ObjstoreSecretContent -Encoding UTF8

# 3. Helm Values Kube-Prometheus Stack (Password Grafana langsung sinkron dari .env)
$PromValuesPath = Join-Path $ManifestsDir "prom-values.yaml"
$PromValuesContent = @"
nodeExporter:
  enabled: false

alertmanager:
  enabled: false

grafana:
  adminPassword: "$env:GRAFANA_PASSWORD"

prometheus:
  prometheusSpec:
    replicas: $env:PROM_REPLICAS
    retention: $env:PROM_RETENTION
    replicaExternalLabelName: "replica"
    prometheusExternalLabelName: "cluster"
    externalLabels:
      cluster: "$env:KUBE_CONTEXT"
    resources:
      requests:
        cpu: "$env:PROM_CPU_REQUEST"
        memory: "$env:PROM_MEM_REQUEST"
      limits:
        cpu: "$env:PROM_CPU_LIMIT"
        memory: "$env:PROM_MEM_LIMIT"
    thanos:
      objectStorageConfig:
        existingSecret:
          name: thanos-objstore-config
          key: objstore.yml
  thanosService:
    enabled: true
  thanosServiceMonitor:
    enabled: true
"@
Set-Content -Path $PromValuesPath -Value $PromValuesContent -Encoding UTF8

# 4. Helm Values Thanos (Official Quay.io Image + Tolerant Probe & Anti-OOM)
$ThanosValuesPath = Join-Path $ManifestsDir "thanos-values.yaml"
$ThanosValuesContent = @"
global:
  security:
    allowInsecureImages: true

image:
  registry: $env:THANOS_IMAGE_REGISTRY
  repository: $env:THANOS_IMAGE_REPO
  tag: $env:THANOS_IMAGE_TAG

existingObjstoreSecret: "thanos-objstore-config"

query:
  enabled: true
  dnsDiscovery:
    enabled: true
    sidecarsService: "$env:RELEASE_PROM-kube-prometheus-thanos-discovery"
    sidecarsNamespace: "$env:NAMESPACE"
  resources:
    requests:
      memory: "$env:THANOS_QUERY_MEM_REQUEST"
    limits:
      memory: "$env:THANOS_QUERY_MEM_LIMIT"

queryFrontend:
  enabled: false

storegateway:
  enabled: true
  persistence:
    enabled: $env:THANOS_STORE_PERSISTENCE
  extraFlags:
    - "--store.enable-index-header-lazy-reader"
  livenessProbe:
    initialDelaySeconds: 30
    periodSeconds: 15
    timeoutSeconds: 10
    failureThreshold: 6
  readinessProbe:
    initialDelaySeconds: 20
    periodSeconds: 10
    timeoutSeconds: 10
    failureThreshold: 6
  resources:
    requests:
      memory: "$env:THANOS_STORE_MEM_REQUEST"
    limits:
      memory: "1536Mi"

compactor:
  enabled: true
  retentionResolutionRaw: 30d
  retentionResolution5m: 90d
  retentionResolution1h: 1y
  persistence:
    enabled: $env:THANOS_COMPACTOR_PERSISTENCE
  resources:
    requests:
      memory: "$env:THANOS_COMPACTOR_MEM_REQUEST"
    limits:
      memory: "$env:THANOS_COMPACTOR_MEM_LIMIT"
"@
Set-Content -Path $ThanosValuesPath -Value $ThanosValuesContent -Encoding UTF8

# 5. Helm Values & Ingress Manifest untuk Argo CD (Ringan + HTTP behind Ingress)
$ArgoValuesPath = Join-Path $ManifestsDir "argocd-values.yaml"
$ArgoValuesContent = @"
configs:
  params:
    server.insecure: true

dex:
  enabled: false

notifications:
  enabled: false

applicationSet:
  enabled: false

controller:
  resources:
    requests:
      memory: "256Mi"
    limits:
      memory: "512Mi"

server:
  resources:
    requests:
      memory: "128Mi"
    limits:
      memory: "256Mi"

repoServer:
  resources:
    requests:
      memory: "128Mi"
    limits:
      memory: "256Mi"
"@
Set-Content -Path $ArgoValuesPath -Value $ArgoValuesContent -Encoding UTF8

$ArgoIngressPath = Join-Path $ManifestsDir "argocd-ingress.yaml"
$ArgoIngressContent = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: argocd-ingress
  namespace: argocd
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTP"
spec:
  ingressClassName: nginx
  rules:
    - host: $env:HOST_ARGOCD
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: argocd-server
                port:
                  number: 80
"@
Set-Content -Path $ArgoIngressPath -Value $ArgoIngressContent -Encoding UTF8

Write-Log "[OK] Seluruh manifest YAML (MinIO, Secret, Values, dan Argo CD) berhasil di-generate." -ForegroundColor Green

# ==============================================================================
# PHASE 3: Update Helm Repositories & Install Ingress-Nginx
# ==============================================================================
Write-Phase "PHASE 3: Helm Repositories & Ingress-Nginx Controller"

Write-Log "[INFO] Memperbarui repositori Helm..." -ForegroundColor Cyan
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx --force-update | Out-Null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update | Out-Null
helm repo add bitnami https://charts.bitnami.com/bitnami --force-update | Out-Null
helm repo add argo https://argoproj.github.io/argo-helm --force-update | Out-Null
helm repo update | Out-Null

$null = cmd /c "kubectl delete validatingwebhookconfiguration ingress-nginx-admission --ignore-not-found=true 2>nul"

Write-Log "[INFO] Memastikan Ingress-Nginx Controller terpasang..." -ForegroundColor Cyan
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx `
    --namespace ingress-nginx --create-namespace `
    --set controller.service.type=LoadBalancer `
    --wait --timeout 5m
Write-Log "[OK] Ingress-Nginx Controller siap." -ForegroundColor Green

# ==============================================================================
# PHASE 4: Deploy MinIO & Secret Object Storage
# ==============================================================================
Write-Phase "PHASE 4: Deploy MinIO Object Storage & Secret"

$null = cmd /c "kubectl delete job minio-create-bucket -n $env:NAMESPACE --ignore-not-found=true 2>nul"
kubectl apply -f $MinioManifestPath | Out-Null
kubectl apply -f $ObjstoreSecretPath | Out-Null

Write-Log "[INFO] Menunggu Pod MinIO siap (Ready)..." -ForegroundColor Cyan
kubectl wait --for=condition=ready pod -l app=$env:RELEASE_MINIO -n $env:NAMESPACE --timeout=240s | Out-Null
Write-Log "[INFO] Menunggu Job pembuatan bucket '$env:MINIO_BUCKET' selesai..." -ForegroundColor Cyan
kubectl wait --for=condition=complete job/minio-create-bucket -n $env:NAMESPACE --timeout=240s | Out-Null
Write-Log "[OK] MinIO dan bucket '$env:MINIO_BUCKET' siap digunakan." -ForegroundColor Green

# ==============================================================================
# PHASE 5: Deploy Kube-Prometheus Stack, Thanos, Argo CD & Ingress
# ==============================================================================
Write-Phase "PHASE 5: Deploy Kube-Prometheus Stack, Thanos, Argo CD & Ingress"

if (-Not (Assert-KubeApiHealthy)) {
    throw "Kubernetes API server tidak merespons sebelum deploy kube-prom."
}

Write-Log "[INFO] Deploying Kube-Prometheus Stack..." -ForegroundColor Cyan
helm upgrade --install $env:RELEASE_PROM prometheus-community/kube-prometheus-stack `
    --namespace $env:NAMESPACE `
    -f $PromValuesPath `
    --wait --timeout 15m
if ($LASTEXITCODE -ne 0) {
    throw "Deploy $env:RELEASE_PROM gagal atau timeout."
}
Write-Log "[OK] Kube-Prometheus Stack berhasil di-deploy." -ForegroundColor Green

if (-Not (Assert-KubeApiHealthy)) {
    throw "Kubernetes API server tidak merespons sebelum deploy Thanos."
}

Write-Log "[INFO] Deploying Thanos ($env:THANOS_IMAGE_REGISTRY/$env:THANOS_IMAGE_REPO`:$env:THANOS_IMAGE_TAG)..." -ForegroundColor Cyan
$thanosStatus = cmd /c "helm status $env:RELEASE_THANOS -n $env:NAMESPACE -o json 2>nul"
if ($thanosStatus -match '"status":"failed"' -or $thanosStatus -match '"status":"pending-') {
    Write-Log "[WARN] Membersihkan rilis Thanos yang gagal sebelumnya..." -ForegroundColor Yellow
    $null = cmd /c "helm uninstall $env:RELEASE_THANOS -n $env:NAMESPACE --no-hooks 2>nul"
}
helm upgrade --install $env:RELEASE_THANOS bitnami/thanos `
    --namespace $env:NAMESPACE `
    -f $ThanosValuesPath `
    --wait --timeout 15m
if ($LASTEXITCODE -ne 0) {
    throw "Deploy $env:RELEASE_THANOS gagal atau timeout."
}
Write-Log "[OK] Thanos berhasil di-deploy." -ForegroundColor Green

# Restart storegateway jika sebelumnya sempat CrashLoopBackOff sebelum MinIO siap
$null = cmd /c "kubectl delete pod -l app.kubernetes.io/component=storegateway -n $env:NAMESPACE --ignore-not-found=true 2>nul"

# Deteksi otomatis nama Service Thanos Query (thanos-query vs thanos-querier)
$ThanosQuerySvcName = "$env:RELEASE_THANOS-query"
$svcCheck = cmd /c "kubectl get svc $ThanosQuerySvcName -n $env:NAMESPACE -o name 2>nul"
if ([string]::IsNullOrWhiteSpace($svcCheck)) {
    $altSvc = cmd /c "kubectl get svc -n $env:NAMESPACE -l app.kubernetes.io/component=query -o jsonpath='{.items[0].metadata.name}' 2>nul"
    if (-Not [string]::IsNullOrWhiteSpace($altSvc)) {
        $ThanosQuerySvcName = $altSvc.Trim("'")
    }
}
Write-Log "[INFO] Menggunakan Service Thanos Query: $ThanosQuerySvcName" -ForegroundColor Cyan

# Generate & terapkan Ingress Manifest untuk Thanos Query, Grafana, dan MinIO Console
$IngressPath = Join-Path $ManifestsDir "monitoring-ingress.yaml"
$IngressContent = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: monitoring-ingress
  namespace: $env:NAMESPACE
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "50m"
spec:
  ingressClassName: nginx
  rules:
    - host: $env:HOST_THANOS
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $ThanosQuerySvcName
                port:
                  number: 9090
    - host: $env:HOST_GRAFANA
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $env:RELEASE_PROM-grafana
                port:
                  number: 80
    - host: $env:HOST_MINIO
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $env:RELEASE_MINIO
                port:
                  number: 9001
"@
Set-Content -Path $IngressPath -Value $IngressContent -Encoding UTF8

Write-Log "[INFO] Menerapkan Monitoring Ingress rules..." -ForegroundColor Cyan
kubectl apply -f $IngressPath | Out-Null

Write-Log "[INFO] Deploying Argo CD..." -ForegroundColor Cyan
helm upgrade --install argocd argo/argo-cd `
    --namespace argocd --create-namespace `
    -f $ArgoValuesPath `
    --wait --timeout 10m
if ($LASTEXITCODE -ne 0) {
    throw "Deploy Argo CD gagal atau timeout."
}

kubectl apply -f $ArgoIngressPath | Out-Null

# Sinkronkan password admin Argo CD dengan ARGOCD_PASSWORD dari .env
$BcryptOutput = kubectl exec -n argocd deploy/argocd-server -- argocd account bcrypt --password $env:ARGOCD_PASSWORD
$BcryptHash   = ($BcryptOutput | Select-Object -Last 1).Trim()
$EncodedHash  = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($BcryptHash))
$EncodedMtime = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")))
$PatchJson    = "{`"data`":{`"admin.password`":`"$EncodedHash`",`"admin.passwordMtime`":`"$EncodedMtime`"}}"
$PatchFile    = Join-Path $ManifestsDir "argocd-secret-patch.json"
Set-Content -Path $PatchFile -Value $PatchJson -Encoding Ascii
kubectl patch secret argocd-secret -n argocd --type merge --patch-file $PatchFile | Out-Null
Remove-Item $PatchFile -Force -ErrorAction SilentlyContinue
$null = cmd /c "kubectl delete secret argocd-initial-admin-secret -n argocd --ignore-not-found=true 2>nul"
kubectl rollout restart deploy/argocd-server -n argocd | Out-Null
kubectl rollout status deploy/argocd-server -n argocd --timeout=120s | Out-Null
Write-Log "[OK] Argo CD siap di http://$env:HOST_ARGOCD." -ForegroundColor Green

# ==============================================================================
# PHASE 6: Konfigurasi Hosts Windows, Verifikasi Pod & Ringkasan Akses
# ==============================================================================
Write-Phase "PHASE 6: Konfigurasi Hosts Lokal & Verifikasi Pod"

$HostsFile = "C:\Windows\System32\drivers\etc\hosts"
$AllDomains = @($env:HOST_THANOS, $env:HOST_GRAFANA, $env:HOST_MINIO, $env:HOST_ARGOCD)
$HostsContent = Get-Content $HostsFile -Raw
$MissingDomains = $AllDomains | Where-Object { $HostsContent -notmatch [regex]::Escape($_) }

if ($MissingDomains.Count -gt 0) {
    $HostsEntry = "127.0.0.1 $($MissingDomains -join ' ')"
    try {
        Add-Content -Path $HostsFile -Value "`n$HostsEntry" -ErrorAction Stop
        ipconfig /flushdns | Out-Null
        Write-Log "[OK] Berhasil menambahkan '$HostsEntry' ke file hosts Windows." -ForegroundColor Green
    } catch {
        Write-Log "[WARN] Gagal menulis ke $HostsFile (butuh Administrator). Jalankan manual di PowerShell Admin:" -ForegroundColor Yellow
        Write-Log "       Add-Content -Path `"$HostsFile`" -Value `"`n$HostsEntry`"" -ForegroundColor White
    }
} else {
    Write-Log "[OK] Entri domain lokal sudah terdaftar di file hosts Windows." -ForegroundColor Green
}

kubectl get pods -n $env:NAMESPACE
kubectl get pods -n argocd
kubectl get ingress -A

Write-Host "`n==================================================================" -ForegroundColor Green
Write-Host " [OK] SETUP LAB MONITORING & ARGO CD SELESAI!" -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "1. Thanos Query UI : http://$env:HOST_THANOS"
Write-Host "2. Grafana UI      : http://$env:HOST_GRAFANA (User: admin | Pass: $env:GRAFANA_PASSWORD)"
Write-Host "3. MinIO Console   : http://$env:HOST_MINIO (User: $env:MINIO_ROOT_USER | Pass: $env:MINIO_ROOT_PASSWORD)"
Write-Host "4. Argo CD UI      : http://$env:HOST_ARGOCD (User: admin | Pass: $env:ARGOCD_PASSWORD)"
Write-Host "`nURL Data Source Prometheus di Grafana: http://$ThanosQuerySvcName.$env:NAMESPACE.svc.cluster.local:9090" -ForegroundColor Cyan