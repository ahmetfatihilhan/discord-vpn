# Discord VPN Kurulum

Sadece Discord'u VPN'den geçirir. Oyunlar, Steam ve tarayıcı normal internette kalır. Windows 10/11, 64 bit.

[![ZIP'i indir](https://img.shields.io/badge/ZIP%27%C4%B0%20%C4%B0ND%C4%B0R-2ea44f?style=for-the-badge&logo=github&logoColor=white)](https://github.com/ahmetfatihilhan/discord-vpn/releases/latest/download/Discord-VPN-Kurulum.zip)

Düğmeye bas, zip doğrudan iner.

Videolu anlatım: https://youtu.be/PvAWE8PY2Vg

## Kurulum

1. Zip'e sağ tıkla, **Tümünü ayıkla** de. Zip'in içinden açma, çalışmaz.
2. **Kur.cmd** dosyasına çift tıkla, Windows sorunca **Evet**'e bas.
3. **E** yaz, Enter'a bas. Yeşil **BİTTİ** yazısını bekle.
4. Discord'u tamamen kapatıp yeniden aç. Kurulu değilse kurulumu kendiliğinden açılır.

Kaldırmak için **Kaldir.cmd** dosyasına çift tıkla, bitince bilgisayarı yeniden başlat.

## Saatin yanındaki simge

Kurulum, sunucuları senin internetinde ölçüp en hızlısını seçer, bu yüzden bir iki dakika sürer.

Yeşilse VPN çalışıyor, üstüne gelince ping'i gösterir. VPN koparsa, Discord açılmazsa ya da ping 1 dakika boyunca normalinin çok üstünde kalırsa kendisi başka sunucuya geçer. Bir dakika kadar sürebilir, Discord o sırada kopar. Yavaş sunucuda kalırsa yarım saat sonra en iyisine döner, sesli konuşma varsa bitmesini bekler. Sağ tıklayıp **Sunucu seç** ile listeden kendin de seçebilirsin. Günde bir kez bu sayfaya bakar, yeni sürüm çıkınca haber verir. Sağ tıklayıp **Güncelle** deyince indirip kurar, sen istemeden kurmaz.

Eski sürümü kuranlar yeni zip'i indirip **Kur.cmd**'yi yeniden çalıştırabilir.

## İçinde ne var?

Zip'in içinde hazır program yok. `Kur.cmd`, programları resmî yerlerinden indirir ve SHA-256 ile değişmemiş olduklarını kontrol eder:

- [wgcf](https://github.com/ViRb3/wgcf): Cloudflare WARP için VPN profili oluşturur
- [WireSock SDK](https://wiresock.net/wiresock-sdk): VPN'i sadece Discord'a uygular, ağ sürücüsü kurar, kişisel kullanım için ücretsizdir
- [Discord](https://discord.com/download): sadece bilgisayarda yoksa

Ayrıca Discord adresleri için DNS kuralı ekler (1.1.1.1) ve simgeyi açılışa koyar. Simge programı senin bilgisayarında [dosyalar/izleyici.cs](dosyalar/izleyici.cs) kaynağından derlenir ve sunucu değiştirebilmek için yönetici yetkisiyle çalışır. Yaptığı her şey bu dosyada ve [dosyalar/kurulum.ps1](dosyalar/kurulum.ps1) içinde okunabilir.

## Bil

- Her internet sağlayıcısında çalışmayabilir.
- VirusTotal, 29 Aralık 2026: Discord 0/68, wgcf 2.3.1 0/66, WireSock 3.10.1 1/70. Tarama garanti değildir, kendin de kontrol et.
- Kurarken Cloudflare ve WireSock kullanım şartlarını kabul etmiş olursun.
- Cloudflare, Discord ve WireSock ile bağlantımız yok. Yaşadığın yerdeki kurallara uymak sana ait.
