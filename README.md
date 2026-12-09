![Jenkins](https://img.shields.io/badge/Jenkins-CI-blue?logo=jenkins)
![ArgoCD](https://img.shields.io/badge/ArgoCD-CD-orange?logo=argo)
![Kubernetes](https://img.shields.io/badge/Kubernetes-GitOps-blue?logo=kubernetes)
![Docker](https://img.shields.io/badge/Docker-Desktop-2496ED?logo=docker)
![Vagrant](https://img.shields.io/badge/Vagrant-Virtualization-1563FF?logo=vagrant)
![Terraform](https://img.shields.io/badge/Terraform-Infrastructure-7B42BC?logo=terraform)
![Nexus](https://img.shields.io/badge/Nexus-Repository-1B1C1D?logo=sonatype)
![SonarQube](https://img.shields.io/badge/SonarQube-Security-4E9BCD?logo=sonarqube)
![Postgres](https://img.shields.io/badge/PostgreSQL-Database-336791?logo=postgresql)
![Vault](https://img.shields.io/badge/Vault-Secrets-FF0000?logo=vault)
![Prometheus](https://img.shields.io/badge/Prometheus-Monitoring-E6522C?logo=prometheus)
![Thanos](https://img.shields.io/badge/Thanos-HA_Metrics-7B42BC?logo=prometheus)
![Grafana](https://img.shields.io/badge/Grafana-Dashboard-F46800?logo=grafana)
![MinIO](https://img.shields.io/badge/MinIO-Object_Storage-C72E49?logo=minio)
![Artemis](https://img.shields.io/badge/ActiveMQ_Artemis-Message_Broker-D22128?logo=apache&logoColor=white)
[![LinkedIn](https://img.shields.io/badge/Connect-LinkedIn-0A66C2?logo=linkedin)](https://www.linkedin.com/in/dedimohammadkurnia/)

# Thanos & Prometheus HA Observability Lab (Minikube)

Proyek laboratorium lokal yang terotomasi menggunakan PowerShell untuk mensimulasikan arsitektur monitoring skala produksi berbasis **Prometheus High Availability (HA)**, **Thanos**, **MinIO (S3-Compatible Object Storage)**, dan **Grafana** di atas **Minikube**.

---

## Arsitektur Sistem

```text
                        ┌─────────────────────────┐
                        │         Grafana         │
                        │   (Unified Dashboard)   │
                        └────────────┬────────────┘
                                     │ PromQL (HTTP)
                                     ▼
                        ┌─────────────────────────┐
                        │      Thanos Query       │
                        │ (Deduplication & Merge) │
                        └─────┬─────────────┬─────┘
                   gRPC       │             │       gRPC
          ┌───────────────────┘             └───────────────────┐
          ▼                                                     ▼
┌───────────────────┐  ┌───────────────────┐          ┌───────────────────┐
│   Prometheus-0    │  │   Prometheus-1    │          │   Thanos Store    │
│ + Thanos Sidecar  │  │ + Thanos Sidecar  │          │      Gateway      │
└─────────┬─────────┘  └─────────┬─────────┘          └─────────┬─────────┘
          │ Upload TSDB          │ Upload TSDB                  │ Read Blocks
          └──────────────────────┼──────────────────────────────┘
                                 ▼
                   ┌───────────────────────────┐
                   │   MinIO Object Storage    │◄──── Thanos Compactor
                   │     (Bucket: thanos)      │      (Downsampling & Retention)
                   └───────────────────────────┘
```

### Komponen yang Di-deploy
* **Kube-Prometheus Stack (2 Replika):** Menjalankan dua instans Prometheus secara *High Availability* yang masing-masing dilengkapi **Thanos Sidecar** untuk ekspos data *real-time* via gRPC dan unggah blok TSDB ke Object Storage.
* **Thanos Query (Querier):** Pintu gerbang tunggal PromQL yang melakukan agregasi dan deduplikasi otomatis antar replika Prometheus serta menggabungkan data *real-time* dan historis.
* **Thanos Store Gateway:** Membaca dan menyajikan blok metrik historis dari MinIO ke Thanos Query.
* **Thanos Compactor:** Melakukan pemadatan blok (*compaction*) dan *downsampling* (5m & 1h) pada data jangka panjang di MinIO.
* **MinIO:** Penyimpanan objek lokal kompatibel S3 untuk retensi metrik jangka panjang.
* **Grafana:** Visualisasi metrik terpusat yang terhubung langsung ke Thanos Query.

---

## Prasyarat Sistem

Pastikan perangkat lunak berikut sudah terpasang dan tersedia di `PATH` Windows Anda:
* **Docker Desktop** (Engine dalam kondisi aktif)
* **Minikube**
* **kubectl**
* **Helm v3+**
* **PowerShell 5.1** atau **PowerShell 7+**

Alokasi *resource* minimal untuk cluster Minikube: **4 vCPU** dan **4 GB RAM**.

---

## Struktur Direktori

```text
thanos-ha-observability-lab/
├── .env                       # Variabel konfigurasi cluster, MinIO, dan Helm release
├── install.ps1                # Script otomasi deployment multi-fase
├── README.md                  # Dokumentasi proyek
└── manifests/                 # Otomatis di-generate saat script dijalankan
    ├── thanos-objstore-secret.yaml
    ├── prom-values.yaml
    └── thanos-values.yaml
```

---

## Cara Menjalankan

1. **Konfigurasi Environment**
   Sesuaikan parameter cluster, kredensial MinIO, atau nama *release* di dalam file `.env` jika diperlukan.

2. **Eksekusi Script Deployment**
   Buka terminal PowerShell di direktori utama proyek dan jalankan:
   ```powershell
   .\install.ps1
   ```
   Script akan mengeksekusi 6 fase secara berurutan: validasi CLI, inisialisasi profil Minikube `thanos-lab`, pembuatan manifest YAML dinamis, instalasi MinIO, pembuatan Kubernetes Secret, serta deployment `kube-prometheus-stack` dan `thanos`.

3. **Verifikasi Status Pod**
   Pastikan seluruh pod di namespace `monitoring` berstatus `Running`:
   ```powershell
   kubectl get pods -n monitoring
   ```

---

## Akses Antarmuka & Pengujian

Buka terminal terpisah untuk melakukan *port-forwarding* ke masing-masing layanan:

| Layanan | Perintah Port-Forward | URL Akses Lokal | Kredensial Default |
| :--- | :--- | :--- | :--- |
| **Thanos Query** | `kubectl port-forward -n monitoring svc/thanos-query 9090:9090` | `http://thanos.local` | - |
| **Grafana** | `kubectl port-forward -n monitoring svc/kube-prom-grafana 3000:80` | `http://grafana.local` | User: `admin` *(Password ditampilkan di akhir output script)* |
| **MinIO Console** | `kubectl port-forward -n monitoring svc/minio-console 9001:9001` | `http://minio.local` | User: `admin` / Pass: `password123` |

### Skenario Eksplorasi yang Disarankan
1. **Cek Koneksi gRPC Stores:** Buka Thanos Query UI (`http://thanos.local/stores`) untuk memverifikasi bahwa 2 endpoint **Sidecar** dan 1 endpoint **Store** terdaftar aktif.
2. **Uji Deduplikasi HA:** Jalankan query `up` di tab **Graph** Thanos Query, lalu nyalakan/matikan fitur **Deduplication** untuk melihat bagaimana label `replica` dilebur menjadi satu metrik tunggal.
3. **Integrasi Data Source Grafana:** Di Grafana, tambahkan Data Source tipe **Prometheus** dengan URL internal:
   `http://thanos-query.monitoring.svc.cluster.local:9090`
4. **Verifikasi Unggahan Blok TSDB:** Setelah cluster berjalan lebih dari **2 jam** (interval pemotongan blok default Prometheus), buka MinIO Console dan periksa kemunculan folder blok ULID di dalam bucket `thanos`.

---

## Pembersihan (Cleanup)

Untuk menghapus seluruh *resource* lab beserta profil Minikube setelah selesai bereksperimen:

```powershell
minikube delete -p thanos-lab
```