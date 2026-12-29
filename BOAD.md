# BOAD: daftar tugas oncmiui14

## Harus dicek sebelum build
- [ ] Perbarui `GAPPS_URL` (parameter kedaluwarsanya kemungkinan sudah lewat)
- [ ] Cek `BASE_ROM_URL` masih bisa diunduh (memakai token)
- [ ] Tambahkan verifikasi checksum untuk semua unduhan

## Perlu ditinjau
- [ ] Kembalikan font yang dibutuhkan (CJK, Arab, dll.) agar teks tidak jadi kotak
- [ ] Nyalakan lagi `boringssl_self_test` dan matikan ADB sejak boot untuk pemakaian harian
- [ ] Samakan README dengan workflow (workflow mengunggah ke Pixeldrain)
- [ ] Pastikan boleh menyebarkan hasil build sebelum mengunggah

## Sebelum flash
- [ ] Backup data dan partisi penting
- [ ] Cek ukuran partisi system di perangkat onclite
- [ ] Siapkan cara recovery kalau bootloop
