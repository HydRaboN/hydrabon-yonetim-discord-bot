#!/usr/bin/env bash
# Botu günceller: git pull -> (gerekirse) pip install -> sözdizimi kontrolü -> pm2 restart
#
# Kullanım:  ./guncelle.sh
# pm2 servisi, çalışma klasörü bu klasör olan süreçten otomatik bulunur.
# Elle belirtmek için:  PM2_ISIM=servis-adi ./guncelle.sh

set -euo pipefail

hata() { echo "❌ $*" >&2; exit 1; }

# pm2 servislerini okur.
#   bul <klasör>  -> klasörde çalışan servislerin adları (çalışan yoksa durmuş olanlar)
#   bilgi <ad>    -> "durum yeniden_başlama_sayısı yorumlayıcı"
pm2_oku() {
    pm2 jlist 2>/dev/null | node -e '
        const [islem, deger] = process.argv.slice(1);
        const metin = require("fs").readFileSync(0, "utf8");
        // pm2, JSON çıktısından önce uyarı satırları basabiliyor
        const satir = metin.split("\n").find(s => /^\[(\{|\])/.test(s.trim()));
        if (!satir) process.exit(1);
        const liste = JSON.parse(satir);
        if (islem === "bul") {
            const bizim = liste.filter(p => p.pm2_env.pm_cwd === deger);
            const calisan = bizim.filter(p => p.pm2_env.status === "online");
            (calisan.length ? calisan : bizim).forEach(p => console.log(p.name));
        } else {
            const p = liste.find(p => p.name === deger);
            if (!p) process.exit(1);
            console.log(p.pm2_env.status, p.pm2_env.restart_time, p.pm2_env.exec_interpreter);
        }
    ' "$@"
}

# Script kendini de güncelleyebildiği için tamamı fonksiyon içinde:
# bash önce hepsini belleğe okur, çalışırken dosyanın değişmesi sorun olmaz.
main() {
    cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

    local komut
    for komut in git pm2 node; do
        command -v "$komut" >/dev/null || hata "'$komut' bulunamadı."
    done

    # --- pm2 servisini bul ---
    local isim="${PM2_ISIM:-}"
    if [ -z "$isim" ]; then
        isim="$(pm2_oku bul "$(pwd -P)")" || hata "pm2 servis listesi okunamadı."
        [ -n "$isim" ] || hata "Bu klasörde çalışan pm2 servisi bulunamadı. Adını elle ver: PM2_ISIM=servis-adi ./guncelle.sh"
        if [ "$(wc -l <<< "$isim")" -gt 1 ]; then
            echo "$isim" >&2
            hata "Bot pm2'de birden fazla kez çalışıyor (yukarıdakiler). Fazla olanı 'pm2 list' ile bulup 'pm2 delete <id>' ile sil."
        fi
    fi

    local durum sayac yorumlayici
    read -r durum sayac yorumlayici <<< "$(pm2_oku bilgi "$isim")"
    [ -n "$durum" ] || hata "'$isim' adında bir pm2 servisi yok."

    # --- Botun kullandığı Python ---
    local python=python3
    if [ -x venv/bin/python ]; then python=venv/bin/python
    elif [ -x .venv/bin/python ]; then python=.venv/bin/python
    fi
    case "$yorumlayici" in *python*) python="$yorumlayici" ;; esac

    # --- Kodu çek ---
    echo "📥 Güncelleniyor (dal: $(git rev-parse --abbrev-ref HEAD), servis: $isim)..."
    git pull --ff-only || hata "git pull başarısız. Bot eski sürümle çalışmaya devam ediyor."

    # Son başarılı güncelleme ayrı tutulur: yarıda kalan bir güncelleme
    # sonraki çalıştırmada "zaten güncel" sanılıp atlanmaz.
    local kayit yeni eski=""
    kayit="$(git rev-parse --git-dir)/son-guncelleme"
    yeni="$(git rev-parse HEAD)"
    if [ -f "$kayit" ]; then eski="$(cat "$kayit")"; fi

    if [ "$eski" = "$yeni" ] && [ "$durum" = "online" ]; then
        echo "✅ Zaten güncel, yeniden başlatmaya gerek yok."
        return 0
    fi

    # --- Bağımlılıklar (yalnızca requirements.txt değiştiyse) ---
    if [ -z "$eski" ] || ! git diff --quiet "$eski" "$yeni" -- requirements.txt; then
        echo "📦 Bağımlılıklar kuruluyor..."
        "$python" -m pip install -q -r requirements.txt || hata "Bağımlılıklar kurulamadı. Bot yeniden başlatılmadı."
    fi

    # --- Bozuk kodla yeniden başlatma ---
    "$python" -m compileall -q main.py database.py cogs || hata "Kodda sözdizimi hatası var. Bot yeniden başlatılmadı."

    echo "🔄 Bot yeniden başlatılıyor..."
    pm2 restart "$isim" >/dev/null || hata "pm2 restart başarısız."

    # --- Açılışta çöküyor mu? ---
    local ilk_sayac
    read -r durum ilk_sayac _ <<< "$(pm2_oku bilgi "$isim")"
    sleep "${BEKLEME:-10}"
    read -r durum sayac _ <<< "$(pm2_oku bilgi "$isim")"
    if [ "$durum" != "online" ] || [ "$sayac" != "$ilk_sayac" ]; then
        hata "Bot açılışta çöküyor (durum: $durum). Log: pm2 logs $isim --lines 50"
    fi

    echo "$yeni" > "$kayit"
    echo "✅ Güncellendi: $(git log -1 --format='%h %s')"
}

main "$@"
exit
