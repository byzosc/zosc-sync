// 界面、托盘和遥控提示共用语言设置。照 design/words.md；那边没有的，照它的口气写。改这里也要改网页 remote.html 里那一份。
// 主机发给手机和网页的话（message、error）也从这里挑一种，写在各自用到的地方：Words.W("中文", "English")。日志只写中文。
using System;
using System.Globalization;
using System.Text.RegularExpressions;

static class Words {
    static volatile string tongue = "en";
    static Words() { Use(""); }
    public static readonly string[] Tongues = { "", "zh", "en", "ja", "es", "fr" };
    public static void Use(string which) {
        string code = string.IsNullOrEmpty(which) ? CultureInfo.CurrentUICulture.TwoLetterISOLanguageName : which;
        tongue = Array.IndexOf(Tongues, code) > 0 ? code : "en";
    }
    public static string Tongue { get { return tongue; } }
    public static bool Zh { get { return tongue == "zh"; } set { Use(value ? "zh" : "en"); } }

    public static string W(string zh, string en) {
        string lang = tongue;
        return lang == "zh" ? zh : Translate(en, lang);
    }

    // Placeholders are substituted after translation so user-supplied names
    // are always literal, even when they contain braces or vertical bars.
    public static string Format(string zh, string en, object value) {
        return string.Format(CultureInfo.CurrentCulture, W(zh, en), value);
    }
    static string Translate(string text, string lang) {
        if (lang == "en" || lang == "zh") return text;
        switch (text) {
            case " has an unknown format: {0} bits": return lang == "ja" ? " の形式が不明です（{0}ビット）" : lang == "es" ? " tiene un formato desconocido de {0} bits" : " a un format inconnu de {0} bits";
            case " ms": return lang == "ja" ? " ミリ秒" : lang == "es" ? " ms" : " ms";
            case " needs a number": return lang == "ja" ? " に数値が必要です" : lang == "es" ? " requiere un número" : " nécessite un nombre";
            case " needs a value": return lang == "ja" ? " に値が必要です" : lang == "es" ? " requiere un valor" : " nécessite une valeur";
            case " refused: ": return lang == "ja" ? " が拒否しました · " : lang == "es" ? " rechazó la solicitud · " : " a refusé · ";
            case ", try {0}": return lang == "ja" ? "、再試行 {0} 回目" : lang == "es" ? ", intento {0}" : ", tentative {0}";
            case "A listener cannot choose outputs": return lang == "ja" ? "受信側では出力を選択できません" : lang == "es" ? "Un receptor no puede elegir salidas" : "Un récepteur ne peut pas choisir les sorties";
            case "Adjust each volume separately. Choose again after stopping or switching sources.": return lang == "ja" ? "音量は個別に調整できます。停止後や送信元の変更後に選び直してください。" : lang == "es" ? "Ajusta cada volumen por separado. Vuelve a elegir al detener o cambiar la fuente." : "Réglez chaque volume séparément. Refaites votre choix après l’arrêt ou un changement de source.";
            case "Aligned. It was 3 ms off": return lang == "ja" ? "調整しました。ずれは3ミリ秒でした" : lang == "es" ? "Sincronizado. Había 3 ms de diferencia" : "Synchronisation effectuée. Écart initial de 3 ms";
            case "Aligned. It was {0} ms off": return lang == "ja" ? "同期しました。ずれは{0}ミリ秒でした" : lang == "es" ? "Sincronizado. Había {0} ms de diferencia" : "Synchronisation effectuée. Écart initial de {0} ms";
            case "Aligning, there will be a few sounds…": return lang == "ja" ? "調整中です。テスト音が鳴ります…" : lang == "es" ? "Sincronizando. Oirás unos tonos…" : "Synchronisation. Quelques sons vont retentir…";
            case "Allow": return lang == "ja" ? "許可" : lang == "es" ? "Permitir" : "Autoriser";
            case "Allow it if both show the same number.": return lang == "ja" ? "両方の番号が同じなら許可してください。" : lang == "es" ? "Permite el acceso si coinciden los números." : "Autorisez si les deux numéros concordent.";
            case "Allowed devices": return lang == "ja" ? "許可したデバイス" : lang == "es" ? "Dispositivos permitidos" : "Appareils autorisés";
            case "Another program uses port 8788, the web remote is off": return lang == "ja" ? "ポート8788が使用中のためウェブリモコンは使えません" : lang == "es" ? "Otra app usa el puerto 8788. Mando web desactivado" : "Le port 8788 est occupé. Télécommande web désactivée";
            case "Another program uses port 8791, the apps can’t reach this computer": return lang == "ja" ? "ポート8791が使用中のためアプリから接続できません" : lang == "es" ? "Otra app usa el puerto 8791. Las apps no pueden conectarse" : "Le port 8791 est occupé. Les apps ne peuvent pas se connecter";
            case "Another program uses the port of the web remote.": return lang == "ja" ? "ウェブリモコンのポートがほかで使用中です。" : lang == "es" ? "Otra app usa el puerto del mando web." : "Le port de la télécommande web est occupé.";
            case "Another program uses the ports, phones and browsers can’t reach this computer": return lang == "ja" ? "ポートが使用中のためスマートフォンとブラウザから接続できません" : lang == "es" ? "Otra app usa los puertos. Los teléfonos y navegadores no pueden conectarse" : "Les ports sont occupés. Les téléphones et navigateurs ne peuvent pas se connecter";
            case "Ask me about new devices": return lang == "ja" ? "新しいデバイスの接続を確認" : lang == "es" ? "Preguntar por dispositivos nuevos" : "Demander pour les nouveaux appareils";
            case "Automatic": return lang == "ja" ? "自動" : lang == "es" ? "Automático" : "Automatique";
            case "Back": return lang == "ja" ? "戻る" : lang == "es" ? "Atrás" : "Retour";
            case "Back to automatic": return lang == "ja" ? "自動に戻す" : lang == "es" ? "Volver al ajuste automático" : "Revenir au réglage automatique";
            case "Bad pairing values": return lang == "ja" ? "ペアリング値が無効です" : lang == "es" ? "Datos de enlace no válidos" : "Données de jumelage incorrectes";
            case "Behind you": return lang == "ja" ? "背後に配置" : lang == "es" ? "Detrás de ti" : "Derrière vous";
            case "Both are muted": return lang == "ja" ? "両方とも消音中" : lang == "es" ? "Ambos silenciados" : "Son coupé sur les deux";
            case "Both will make a few sounds, for about ten seconds": return lang == "ja" ? "両方から約10秒間テスト音が鳴ります" : lang == "es" ? "Ambos emitirán tonos durante unos diez segundos" : "Les deux émettront des sons pendant environ dix secondes";
            case "Can’t get at the computer’s own sound": return lang == "ja" ? "コンピュータの音声を取得できません" : lang == "es" ? "No se puede captar el audio del ordenador" : "Impossible de capter le son de l’ordinateur";
            case "Can’t get at the computer’s sound": return lang == "ja" ? "コンピュータの音声を取得できません" : lang == "es" ? "No se puede captar el audio del ordenador" : "Impossible de capter le son de l’ordinateur";
            case "Can’t reach the HomePod": return lang == "ja" ? "HomePodに接続できません" : lang == "es" ? "No se puede conectar al HomePod" : "HomePod inaccessible";
            case "Can’t reach the HomePod: ": return lang == "ja" ? "HomePodに接続できません · " : lang == "es" ? "HomePod inaccesible · " : "HomePod inaccessible · ";
            case "Can’t reach {0}": return lang == "ja" ? "{0}に接続できません" : lang == "es" ? "No se puede conectar con {0}" : "Connexion à {0} impossible";
            case "Check its power and network, then try again": return lang == "ja" ? "電源とネットワークを確認して再試行してください" : lang == "es" ? "Comprueba la alimentación y la red y vuelve a intentarlo" : "Vérifiez l’alimentation et le réseau puis réessayez";
            case "Check its power, then start again on that device": return lang == "ja" ? "電源を確認し、接続先でもう一度再生してください" : lang == "es" ? "Comprueba la alimentación y reinicia la reproducción en ese dispositivo" : "Vérifiez l’alimentation puis relancez la lecture sur cet appareil";
            case "Check that it has power, then try again": return lang == "ja" ? "電源を確認して再試行してください" : lang == "es" ? "Comprueba que esté encendido y vuelve a intentarlo" : "Vérifiez l’alimentation puis réessayez";
            case "Choose 0 or 1 for each output": return lang == "ja" ? "各出力に0または1を指定してください" : lang == "es" ? "Elige 0 o 1 para cada salida" : "Choisissez 0 ou 1 pour chaque sortie";
            case "Choose Anyone On the Same Network,": return lang == "ja" ? "同じネットワーク上の全員を許可し、" : lang == "es" ? "Elige Cualquiera en la misma red," : "Autorisez le même réseau,";
            case "Choose another speaker": return lang == "ja" ? "別のスピーカーを選択" : lang == "es" ? "Elegir otro altavoz" : "Choisir une autre enceinte";
            case "Tap a speaker to enable it": return lang == "ja" ? "スピーカーをタップしてオンにします" : lang == "es" ? "Toca un altavoz para activarlo" : "Touchez une enceinte pour l’activer";
            case "Click Allow on the computer, number ": return lang == "ja" ? "コンピュータで「許可」をクリックしてください。番号 " : lang == "es" ? "Pulsa Permitir en el ordenador, número " : "Cliquez sur Autoriser sur l’ordinateur, numéro ";
            case "Computer": return lang == "ja" ? "コンピュータ" : lang == "es" ? "Ordenador" : "Ordinateur";
            case "Computer only": return lang == "ja" ? "コンピュータのみ" : lang == "es" ? "Solo el ordenador" : "Ordinateur seul";
            case "Computer speakers are not selected.": return lang == "ja" ? "コンピュータのスピーカーは未選択です。" : lang == "es" ? "Los altavoces del ordenador no están seleccionados." : "Les enceintes de l’ordinateur ne sont pas sélectionnées.";
            case "Connect again there, and this asks again": return lang == "ja" ? "もう一度接続すると再確認します" : lang == "es" ? "Vuelve a conectar allí para repetir la solicitud" : "Reconnectez-vous pour réessayer";
            case "Connect speakers or headphones to it": return lang == "ja" ? "スピーカーかヘッドフォンを接続してください" : lang == "es" ? "Conecta altavoces o auriculares" : "Branchez des enceintes ou un casque";
            case "Connecting": return lang == "ja" ? "接続中" : lang == "es" ? "Conectando" : "Connexion";
            case "Connecting…": return lang == "ja" ? "接続中…" : lang == "es" ? "Conectando…" : "Connexion…";
            case "Connection lost, getting it back": return lang == "ja" ? "接続が切れました。再接続中です" : lang == "es" ? "Conexión perdida. Reconectando…" : "Connexion perdue. Reconnexion…";
            case "Could not align: ": return lang == "ja" ? "同期失敗 · " : lang == "es" ? "No se pudo sincronizar · " : "Échec de synchronisation · ";
            case "Could not connect: ": return lang == "ja" ? "接続失敗 · " : lang == "es" ? "Error de conexión · " : "Échec de connexion · ";
            case "Could not decrypt the control channel": return lang == "ja" ? "制御チャンネルを復号できません" : lang == "es" ? "No se pudo descifrar el canal de control" : "Impossible de déchiffrer le canal de contrôle";
            case "Delay": return lang == "ja" ? "遅延" : lang == "es" ? "Retardo" : "Décalage";
            case "Don’t allow": return lang == "ja" ? "許可しない" : lang == "es" ? "No permitir" : "Refuser";
            case "Drag one, all of them move": return lang == "ja" ? "1つ動かすとすべて動きます" : lang == "es" ? "Al mover uno se mueven todos" : "Déplacez-en un pour les régler tous";
            case "Each on its own": return lang == "ja" ? "個別に調整" : lang == "es" ? "Por separado" : "Séparément";
            case "For a speaker behind you: voices stay in front, it plays the music around them": return lang == "ja" ? "背面のスピーカー用。声は前方に残し、周りの音楽を再生します" : lang == "es" ? "Para un altavoz trasero. Las voces quedan delante y la música te envuelve" : "Pour une enceinte arrière. Les voix restent devant et la musique vous entoure";
            case "From {0}. Not yours? Remove it under Allowed devices": return lang == "ja" ? "接続元 {0}。心当たりがなければ許可したデバイスから削除してください" : lang == "es" ? "Desde {0}. Si no es tuyo, elimínalo en Dispositivos permitidos" : "Depuis {0}. Si vous ne reconnaissez pas cet appareil, retirez-le des appareils autorisés";
            case "Getting in step": return lang == "ja" ? "同期中" : lang == "es" ? "Sincronizando" : "Synchronisation";
            case "Getting in step again": return lang == "ja" ? "再同期中" : lang == "es" ? "Sincronizando de nuevo" : "Resynchronisation";
            case "Hear an echo? Drag until it is one sound": return lang == "ja" ? "音が二重に聞こえたら、1つに聞こえるまでドラッグしてください" : lang == "es" ? "Si hay eco, arrastra hasta oír un solo sonido" : "En cas d’écho, faites glisser jusqu’à entendre un seul son";
            case "HomePod only": return lang == "ja" ? "HomePod のみ" : lang == "es" ? "Solo HomePod" : "HomePod uniquement";
            case "In step again": return lang == "ja" ? "再同期しました" : lang == "es" ? "Sincronizados de nuevo" : "De nouveau synchronisées";
            case "In the Home app: Home Settings, Speakers & TV.": return lang == "ja" ? "ホームの「ホーム設定」で「スピーカーとテレビ」を開き、" : lang == "es" ? "En Casa, abre Ajustes de la casa y Altavoces y televisores." : "Dans Maison, ouvrez Réglages du domicile puis Enceintes et téléviseurs.";
            case "Invalid speaker command": return lang == "ja" ? "無効なスピーカーコマンド" : lang == "es" ? "Comando de altavoz no válido" : "Commande d’enceinte incorrecte";
            case "Retrying automatically…": return lang == "ja" ? "自動で再試行しています…" : lang == "es" ? "Reintentando automáticamente…" : "Nouvelle tentative automatique…";
            case "This code is no longer valid": return lang == "ja" ? "このコードはもう使えません" : lang == "es" ? "Este código ya no es válido" : "Ce code n’est plus valide";
            case "Get a new code": return lang == "ja" ? "新しいコードを表示" : lang == "es" ? "Obtener otro código" : "Obtenir un nouveau code";
            case "It did not play": return lang == "ja" ? "再生できませんでした" : lang == "es" ? "No se pudo reproducir" : "Échec de la lecture";
            case "It did not play, trying again": return lang == "ja" ? "再生できませんでした。再試行中です" : lang == "es" ? "No se pudo reproducir. Reintentando…" : "Lecture impossible. Nouvel essai…";
            case "It has stopped waiting.": return lang == "ja" ? "待機を終了しました。" : lang == "es" ? "Dejó de esperar." : "La demande a expiré.";
            case "It is aligning already, wait until that is done": return lang == "ja" ? "同期が終わるまでお待ちください" : lang == "es" ? "Espera a que termine la sincronización" : "Attendez la fin de la synchronisation";
            case "It is in the tray, next to the clock. Click it to open, right-click it to quit": return lang == "ja" ? "時計の横のアイコンをクリックして開き、右クリックして終了できます" : lang == "es" ? "Pulsa el icono junto al reloj para abrirlo. Haz clic derecho para salir" : "Cliquez sur l’icône près de l’horloge pour ouvrir. Faites un clic droit pour quitter";
            case "It is playing the sound of {0}, stop that first": return lang == "ja" ? "先に{0}の再生を停止してください" : lang == "es" ? "Detén primero la reproducción de {0}" : "Arrêtez d’abord la lecture de {0}";
            case "It joins in as soon as it answers": return lang == "ja" ? "応答すると自動的に参加します" : lang == "es" ? "Se unirá en cuanto responda" : "L’enceinte rejoindra la lecture dès sa réponse";
            case "It joins in once it is on the same network": return lang == "ja" ? "同じネットワークに接続すると参加します" : lang == "es" ? "Se unirá al conectarse a la misma red" : "L’enceinte rejoindra la lecture sur le même réseau";
            case "It needs the Steam Streaming Speakers.": return lang == "ja" ? "Steam Streaming Speakersが必要です。" : lang == "es" ? "Se necesita Steam Streaming Speakers." : "Steam Streaming Speakers est nécessaire.";
            case "It stopped halfway": return lang == "ja" ? "途中で停止しました" : lang == "es" ? "Se detuvo a mitad del proceso" : "Arrêt en cours de route";
            case "It’s no longer waiting": return lang == "ja" ? "待機を終了しました" : lang == "es" ? "Ya no está esperando" : "L’appareil n’attend plus";
            case "Language": return lang == "ja" ? "言語" : lang == "es" ? "Idioma" : "Langue";
            case "Let the computer listen and align": return lang == "ja" ? "コンピュータで音を聴いて同期" : lang == "es" ? "Sincronizar con el micrófono del ordenador" : "Synchroniser avec le micro de l’ordinateur";
            case "Link volumes": return lang == "ja" ? "音量を連動" : lang == "es" ? "Vincular volumen" : "Lier les volumes";
            case "Long": return lang == "ja" ? "長い" : lang == "es" ? "Alta" : "Élevée";
            case "Looking for speakers": return lang == "ja" ? "スピーカーを検索中" : lang == "es" ? "Buscando altavoces" : "Recherche d’enceintes";
            case "Looking for {0}": return lang == "ja" ? "{0}を検索中" : lang == "es" ? "Buscando {0}" : "Recherche de {0}";
            case "Main pair in sync": return lang == "ja" ? "メインの2台が同期しました" : lang == "es" ? "Par principal sincronizado" : "Paire principale synchronisée";
            case "More speakers": return lang == "ja" ? "ほかのスピーカー" : lang == "es" ? "Más altavoces" : "Autres enceintes";
            case "Restore previous speakers ({0})": return lang == "ja" ? "前のスピーカーに戻す（{0}）" : lang == "es" ? "Recuperar altavoces ({0})" : "Rétablir les enceintes ({0})";
            case "Previously {0}%": return lang == "ja" ? "前回 {0}%" : lang == "es" ? "Antes {0} %" : "Avant {0} %";
            case "Some speakers are no longer available": return lang == "ja" ? "一部のスピーカーは使えません" : lang == "es" ? "Algunos altavoces ya no están disponibles" : "Certaines enceintes ne sont plus disponibles";
            case "Mute": return lang == "ja" ? "消音" : lang == "es" ? "Silenciar" : "Couper le son";
            case "Mute all selected speakers": return lang == "ja" ? "選択したスピーカーをすべて消音" : lang == "es" ? "Silenciar los altavoces seleccionados" : "Couper le son des enceintes choisies";
            case "Next": return lang == "ja" ? "次へ" : lang == "es" ? "Siguiente" : "Suivant";
            case "No event channel": return lang == "ja" ? "イベントチャンネルがありません" : lang == "es" ? "No hay canal de eventos" : "Aucun canal d’événements";
            case "No other speaker found": return lang == "ja" ? "ほかのスピーカーが見つかりません" : lang == "es" ? "No se encontró otro altavoz" : "Aucune autre enceinte trouvée";
            case "No speakers selected": return lang == "ja" ? "スピーカー未選択" : lang == "es" ? "Ningún altavoz seleccionado" : "Aucune enceinte sélectionnée";
            case "No such speaker": return lang == "ja" ? "そのスピーカーはありません" : lang == "es" ? "No existe ese altavoz" : "Enceinte inconnue";
            case "Nobody clicked Allow, try again in a while": return lang == "ja" ? "許可されませんでした。しばらく待って再試行してください" : lang == "es" ? "Nadie pulsó Permitir. Reinténtalo más tarde" : "Personne n’a cliqué sur Autoriser. Réessayez plus tard";
            case "Nobody is signed in at the computer. Sign in there": return lang == "ja" ? "コンピュータにサインインしてください" : lang == "es" ? "Nadie ha iniciado sesión. Inicia sesión en el ordenador" : "Ouvrez une session sur l’ordinateur";
            case "Nobody is signed in on the computer": return lang == "ja" ? "パソコンに誰もログインしていません" : lang == "es" ? "Nadie ha iniciado sesión en el ordenador" : "Aucune session ouverte sur l’ordinateur";
            case "None yet": return lang == "ja" ? "まだありません" : lang == "es" ? "Ninguno aún" : "Aucun pour le moment";
            case "Normal": return lang == "ja" ? "標準" : lang == "es" ? "Normal" : "Normale";
            case "Not selected": return lang == "ja" ? "未選択" : lang == "es" ? "Sin seleccionar" : "Non sélectionné";
            case "Nothing is playing": return lang == "ja" ? "再生していません" : lang == "es" ? "No se está reproduciendo nada" : "Aucune lecture en cours";
            case "OK": return lang == "ja" ? "OK" : lang == "es" ? "Aceptar" : "OK";
            case "Off": return lang == "ja" ? "停止中" : lang == "es" ? "Detenido" : "À l’arrêt";
            case "Off: nobody new gets in, except with the code": return lang == "ja" ? "オフのときはコードでのみ参加できます" : lang == "es" ? "Si se desactiva, solo se puede acceder con el código" : "Si désactivé, seul le code permet de se connecter";
            case "Only the computer for now": return lang == "ja" ? "現在はコンピュータのみ" : lang == "es" ? "De momento, solo el ordenador" : "Ordinateur seul pour le moment";
            case "Only the computer’s speakers play": return lang == "ja" ? "コンピュータのスピーカーだけで再生中です" : lang == "es" ? "Solo suenan los altavoces del ordenador" : "Seules les enceintes de l’ordinateur jouent";
            case "Open": return lang == "ja" ? "開く" : lang == "es" ? "Abrir" : "Ouvrir";
            case "Open it under the address of this computer": return lang == "ja" ? "このコンピュータのアドレスから開いてください" : lang == "es" ? "Ábrelo con la dirección del ordenador" : "Ouvrez avec l’adresse de cet ordinateur";
            case "Or open this in a browser: ": return lang == "ja" ? "ブラウザで開く " : lang == "es" ? "O abre en el navegador " : "Ou ouvrez dans le navigateur ";
            case "ZoscSync": return lang == "ja" ? "ZoscSync" : lang == "es" ? "ZoscSync" : "ZoscSync";
            case "ZoscSync is still running": return lang == "ja" ? "ZoscSyncは起動中です" : lang == "es" ? "ZoscSync sigue activo" : "ZoscSync est toujours actif";
            case "Overall delay": return lang == "ja" ? "全体の遅延" : lang == "es" ? "Latencia general" : "Latence globale";
            case "Pairing": return lang == "ja" ? "ペアリング中" : lang == "es" ? "Enlazando" : "Jumelage";
            case "Pairing with the HomePod failed": return lang == "ja" ? "HomePodのペアリングに失敗しました" : lang == "es" ? "No se pudo enlazar el HomePod" : "Échec du jumelage avec le HomePod";
            case "Pause": return lang == "ja" ? "一時停止" : lang == "es" ? "Pausa" : "Pause";
            case "Play": return lang == "ja" ? "再生" : lang == "es" ? "Reproducir" : "Lecture";
            case "Play something to hear it": return lang == "ja" ? "音声を再生してみてください" : lang == "es" ? "Reproduce algo para oírlo" : "Lancez un son pour l’écouter";
            case "Play together": return lang == "ja" ? "一緒に再生" : lang == "es" ? "Reproducir juntos" : "Lire ensemble";
            case "Playing": return lang == "ja" ? "再生中" : lang == "es" ? "Reproduciendo" : "Lecture en cours";
            case "Playing from {0}": return lang == "ja" ? "{0}の音声を再生中" : lang == "es" ? "Reproduciendo desde {0}" : "Lecture depuis {0}";
            case "Plug it in again, or choose another one": return lang == "ja" ? "再接続するか、別の機器を選んでください" : lang == "es" ? "Vuelve a conectarlo o elige otro" : "Rebranchez-le ou choisissez-en un autre";
            case "Plug it in, on the same network as this computer": return lang == "ja" ? "電源を入れ、コンピュータと同じネットワークに接続してください" : lang == "es" ? "Enciéndelo y conéctalo a la misma red que el ordenador" : "Branchez l’enceinte sur le même réseau que l’ordinateur";
            case "Plug the speaker in,": return lang == "ja" ? "スピーカーの電源を入れ、" : lang == "es" ? "Enciende el altavoz y conéctalo" : "Branchez l’enceinte et connectez-la";
            case "Previous": return lang == "ja" ? "前へ" : lang == "es" ? "Anterior" : "Précédent";
            case "Quit": return lang == "ja" ? "終了" : lang == "es" ? "Salir" : "Quitter";
            case "Remove": return lang == "ja" ? "削除" : lang == "es" ? "Eliminar" : "Supprimer";
            case "Scan it with your phone’s camera,": return lang == "ja" ? "同じWi-Fiのスマートフォンで" : lang == "es" ? "Escanea con la cámara del teléfono" : "Scannez avec le téléphone";
            case "Choose a computer to receive audio from.": return lang == "ja" ? "音声の送信元を選んでください。" : lang == "es" ? "Elige el ordenador del que quieres recibir audio." : "Choisissez l’ordinateur dont vous voulez recevoir le son.";
            case "To receive Mac audio, enable “Other devices may play here” in ZoscSync settings on the Mac.": return lang == "ja" ? "Mac の音声を受信するには、Mac の ZoscSync 設定で「ほかの機器からの再生を許可」をオンにしてください。" : lang == "es" ? "Para recibir el audio del Mac, activa «Permitir reproducir desde otros dispositivos» en los ajustes de ZoscSync del Mac." : "Pour recevoir le son du Mac, activez « Autoriser la lecture depuis d’autres appareils » dans les réglages d’ZoscSync sur le Mac.";
            case "Search again": return lang == "ja" ? "再検索" : lang == "es" ? "Volver a buscar" : "Relancer la recherche";
            case "Searching…": return lang == "ja" ? "検索中…" : lang == "es" ? "Buscando…" : "Recherche…";
            case "Select both primary outputs first": return lang == "ja" ? "先に両方のメイン出力を選択してください" : lang == "es" ? "Selecciona ambas salidas principales" : "Sélectionnez les deux sorties principales";
            case "Select both the computer speaker and HomePod first": return lang == "ja" ? "先にコンピュータとHomePodの両方を選択してください" : lang == "es" ? "Selecciona el ordenador y el HomePod primero" : "Sélectionnez d’abord l’ordinateur et le HomePod";
            case "Settings": return lang == "ja" ? "設定" : lang == "es" ? "Ajustes" : "Réglages";
            case "Short": return lang == "ja" ? "短い" : lang == "es" ? "Baja" : "Faible";
            case "Sign in there first": return lang == "ja" ? "先にログインしてください" : lang == "es" ? "Inicia sesión allí primero" : "Ouvrez d’abord une session sur cet appareil";
            case "Slower than usual, hold on": return lang == "ja" ? "いつもより時間がかかっています" : lang == "es" ? "Tarda más de lo habitual. Espera un momento" : "Un instant, cela prend plus de temps que prévu";
            case "Something fills the computer’s screen. It asks once that is over": return lang == "ja" ? "フルスクリーン表示が終わると確認が表示されます" : lang == "es" ? "Aparecerá al salir del modo de pantalla completa" : "La demande s’affichera à la sortie du plein écran";
            case "Sound from phones and Macs still works": return lang == "ja" ? "スマートフォンとMacの音声は再生できます" : lang == "es" ? "El audio de teléfonos y Mac sigue funcionando" : "Le son des téléphones et des Mac reste disponible";
            case "Speakers selected": return lang == "ja" ? "選択中のスピーカー" : lang == "es" ? "Altavoces seleccionados" : "Enceintes sélectionnées";
            case "Start playback": return lang == "ja" ? "再生開始" : lang == "es" ? "Iniciar reproducción" : "Lancer la lecture";
            case "Choose speakers, then start playback from Home.": return lang == "ja" ? "スピーカーを選び、ホームで再生を開始します。" : lang == "es" ? "Elige altavoces y pulsa reproducir en Inicio." : "Choisissez les enceintes, puis lancez la lecture depuis l’accueil.";
            case "Selected": return lang == "ja" ? "選択済み" : lang == "es" ? "Elegido" : "Sélectionnée";
            case "Tap to select": return lang == "ja" ? "タップで選択" : lang == "es" ? "Toca para elegir" : "Choisir";
            case "Ready to play": return lang == "ja" ? "再生の準備完了" : lang == "es" ? "Listo para reproducir" : "Prêt à lire";
            case "{0} speakers selected": return lang == "ja" ? "選択中のスピーカー：{0}" : lang == "es" ? "Altavoces elegidos ({0})" : "Enceintes choisies ({0})";
            case "Start playing together first": return lang == "ja" ? "先に同時再生を開始してください" : lang == "es" ? "Primero inicia la reproducción conjunta" : "Lancez d’abord la lecture simultanée";
            case "Stop receiving": return lang == "ja" ? "受信を停止" : lang == "es" ? "Dejar de recibir" : "Arrêter la réception";
            case "This PC is a speaker": return lang == "ja" ? "この PC はスピーカーです" : lang == "es" ? "Este PC es un altavoz" : "Ce PC sert d’enceinte";
            case "Enable this PC on the host": return lang == "ja" ? "送信元でこの PC のスピーカーをオンにしてください" : lang == "es" ? "Activa este PC en el equipo de origen" : "Activez ce PC sur l’appareil source";
            case "Allow the connection on the host": return lang == "ja" ? "送信元で接続を許可してください" : lang == "es" ? "Autoriza la conexión en el equipo de origen" : "Autorisez la connexion sur l’appareil source";
            case "Waiting for playback": return lang == "ja" ? "再生待ち" : lang == "es" ? "Esperando la reproducción" : "En attente de lecture";
            case "Receiving audio": return lang == "ja" ? "音声を受信中" : lang == "es" ? "Recibiendo audio" : "Réception du son";
            case "Synchronizing": return lang == "ja" ? "同期中" : lang == "es" ? "Sincronizando" : "Synchronisation";
            case "Reconnecting…": return lang == "ja" ? "再接続中…" : lang == "es" ? "Reconectando…" : "Reconnexion…";
            case "Disconnected. Reconnect to the host": return lang == "ja" ? "切断されました。送信元に再接続してください" : lang == "es" ? "Vuelve a conectarte al equipo de origen" : "Reconnectez-vous à l’appareil source";
            case "Cannot receive audio": return lang == "ja" ? "音声を受信できません" : lang == "es" ? "No se puede recibir audio" : "Réception du son impossible";
            case "Stop": return lang == "ja" ? "停止" : lang == "es" ? "Detener" : "Arrêter";
            case "Takes a few seconds": return lang == "ja" ? "数秒かかります" : lang == "es" ? "Tarda unos segundos" : "Cela prend quelques secondes";
            case "That did not work. It needs a microphone and a quiet room": return lang == "ja" ? "調整できませんでした。マイクと静かな環境が必要です" : lang == "es" ? "No se pudo ajustar. Hace falta un micrófono y silencio" : "Échec du réglage. Il faut un micro et une pièce calme";
            case "That is not a device id": return lang == "ja" ? "無効なデバイスIDです" : lang == "es" ? "Identificador de dispositivo no válido" : "Identifiant d’appareil incorrect";
            case "That speaker can’t be used right now": return lang == "ja" ? "このスピーカーは現在使用できません" : lang == "es" ? "Ese altavoz no está disponible ahora" : "Cette enceinte est indisponible";
            case "The HomePod gave no port for the sound": return lang == "ja" ? "HomePodが音声ポートを指定しませんでした" : lang == "es" ? "El HomePod no indicó un puerto de audio" : "Le HomePod n’a pas fourni de port audio";
            case "The HomePod hung up": return lang == "ja" ? "HomePodが接続を終了しました" : lang == "es" ? "El HomePod cerró la conexión" : "Le HomePod a coupé la connexion";
            case "The HomePod is gone: ": return lang == "ja" ? "HomePodが切断されました · " : lang == "es" ? "HomePod desconectado · " : "HomePod déconnecté · ";
            case "The HomePod only plays for people of its home": return lang == "ja" ? "HomePodはホームのメンバーだけが再生できます" : lang == "es" ? "El HomePod solo admite miembros de la casa" : "Le HomePod est réservé aux membres du domicile";
            case "The HomePod refused to pair ": return lang == "ja" ? "HomePodがペアリングを拒否しました " : lang == "es" ? "El HomePod rechazó el enlace " : "Le HomePod a refusé le jumelage ";
            case "The HomePod wants a password": return lang == "ja" ? "HomePodにパスワードが必要です" : lang == "es" ? "El HomePod pide contraseña" : "Le HomePod demande un mot de passe";
            case "The computer did not allow it, try again in a while": return lang == "ja" ? "コンピュータが拒否しました。しばらく待って再試行してください" : lang == "es" ? "Acceso denegado. Reinténtalo más tarde" : "Accès refusé. Réessayez plus tard";
            case "The computer has just asked about another device, wait a moment": return lang == "ja" ? "別のデバイスを確認しました。少し待ってください" : lang == "es" ? "Se acaba de solicitar otro acceso. Espera un momento" : "Une autre demande vient d’être envoyée. Patientez";
            case "The computer has no microphone": return lang == "ja" ? "コンピュータにマイクがありません" : lang == "es" ? "El ordenador no tiene micrófono" : "L’ordinateur n’a pas de micro";
            case "The computer has no speaker": return lang == "ja" ? "パソコンにスピーカーがありません" : lang == "es" ? "El ordenador no tiene altavoces" : "L’ordinateur n’a pas de haut-parleur";
            case "The computer has stopped asking about new devices. The QR code on its screen lets you in": return lang == "ja" ? "コンピュータの画面に表示されるQRコードで接続してください" : lang == "es" ? "El ordenador ya no pregunta. Usa el código QR de su pantalla" : "L’ordinateur ne demande plus d’autorisation. Scannez le code QR à l’écran";
            case "The computer has taken the permission back": return lang == "ja" ? "コンピュータが許可を取り消しました" : lang == "es" ? "El ordenador revocó el permiso" : "L’ordinateur a retiré l’autorisation";
            case "The computer is asking about another device, wait a moment": return lang == "ja" ? "別のデバイスを確認中です。少し待ってください" : lang == "es" ? "Se está pidiendo permiso para otro dispositivo. Espera" : "Autorisation d’un autre appareil en cours. Patientez";
            case "The computer is busy, look again in a moment": return lang == "ja" ? "コンピュータが処理中です。少し待ってください" : lang == "es" ? "El ordenador está ocupado. Vuelve en un momento" : "L’ordinateur est occupé. Réessayez dans un instant";
            case "The computer is locked. It asks once somebody unlocks it": return lang == "ja" ? "コンピュータがロック中です。解除後に確認が表示されます" : lang == "es" ? "El ordenador está bloqueado. Preguntará al desbloquearse" : "L’ordinateur est verrouillé. La demande s’affichera au déverrouillage";
            case "The computer is not on your home network,": return lang == "ja" ? "コンピュータが自宅のネットワークに接続されていないため、" : lang == "es" ? "El ordenador no está en tu red local" : "L’ordinateur est hors du réseau local,";
            case "The computer keeps playing.": return lang == "ja" ? "コンピュータでの再生は続きます。" : lang == "es" ? "El ordenador sigue reproduciendo." : "La lecture continue sur l’ordinateur.";
            case "The computer speaker disconnected": return lang == "ja" ? "コンピュータのスピーカーが切断されました" : lang == "es" ? "El altavoz del ordenador se desconectó" : "L’enceinte de l’ordinateur s’est déconnectée";
            case "The computer was too busy for a moment": return lang == "ja" ? "パソコンの負荷が一時的に高くなりました" : lang == "es" ? "El ordenador estuvo ocupado un momento" : "L’ordinateur était momentanément occupé";
            case "The computer was too busy for a moment, getting in step again": return lang == "ja" ? "コンピュータが一時的に高負荷になりました。再同期中です" : lang == "es" ? "El ordenador estaba ocupado. Sincronizando de nuevo" : "L’ordinateur était occupé. Resynchronisation";
            case "The computer’s speaker is gone": return lang == "ja" ? "パソコンのスピーカーが外れました" : lang == "es" ? "Se desconectó el altavoz del ordenador" : "Le haut-parleur de l’ordinateur est déconnecté";
            case "The header X-OscSync-Id is missing, 16 to 64 letters and digits": return lang == "ja" ? "X-OscSync-Id ヘッダーが必要です。英数字16～64文字です" : lang == "es" ? "Falta X-OscSync-Id, de 16 a 64 caracteres alfanuméricos" : "En-tête X-OscSync-Id manquant, 16 à 64 caractères alphanumériques";
            case "The microphone could not hear it. Turn the volume up a little, keep the room quiet and try again": return lang == "ja" ? "マイクに音が届きません。少し音量を上げ、静かな環境で再試行してください" : lang == "es" ? "El micrófono no lo oyó. Sube un poco el volumen y reinténtalo en silencio" : "Le micro n’a rien capté. Montez légèrement le volume et réessayez au calme";
            case "The microphone gives no sound": return lang == "ja" ? "マイクから音が届きません" : lang == "es" ? "El micrófono no capta sonido" : "Le micro ne capte aucun son";
            case "The other speaker": return lang == "ja" ? "もう一方のスピーカー" : lang == "es" ? "El otro altavoz" : "L’autre enceinte";
            case "The player does not answer": return lang == "ja" ? "プレーヤーが応答しません" : lang == "es" ? "El reproductor no responde" : "Le lecteur ne répond pas";
            case "The same": return lang == "ja" ? "同じ" : lang == "es" ? "Igual" : "Identique";
            case "The same sound as the computer": return lang == "ja" ? "パソコンと同じ音声" : lang == "es" ? "El mismo audio que el ordenador" : "Le même son que l’ordinateur";
            case "The selected HomePod is missing": return lang == "ja" ? "選択したHomePodが見つかりません" : lang == "es" ? "Falta el HomePod elegido" : "HomePod sélectionné introuvable";
            case "The selected speaker is missing": return lang == "ja" ? "選択したスピーカーが見つかりません" : lang == "es" ? "Falta el altavoz elegido" : "Enceinte sélectionnée introuvable";
            case "The sound is on hold.": return lang == "ja" ? "音声を一時停止しています。" : lang == "es" ? "El audio está en pausa." : "Le son est en attente.";
            case "The three measurements don’t agree, try again": return lang == "ja" ? "3回の測定結果が一致しません。再試行してください" : lang == "es" ? "Las tres mediciones no coinciden. Reinténtalo" : "Les trois mesures diffèrent. Réessayez";
            case "The virtual sound device Steam Streaming Speakers is missing": return lang == "ja" ? "仮想デバイスSteam Streaming Speakersが見つかりません" : lang == "es" ? "Falta el dispositivo virtual Steam Streaming Speakers" : "Périphérique virtuel Steam Streaming Speakers introuvable";
            case "This computer": return lang == "ja" ? "このコンピュータ" : lang == "es" ? "Este ordenador" : "Cet ordinateur";
            case "This computer takes no new devices": return lang == "ja" ? "新しいデバイスの接続を受け付けていません" : lang == "es" ? "El ordenador no acepta dispositivos nuevos" : "Cet ordinateur refuse les nouveaux appareils";
            case "This connection cannot choose speakers": return lang == "ja" ? "この接続ではスピーカーを選択できません" : lang == "es" ? "Esta conexión no puede elegir altavoces" : "Impossible de choisir les enceintes avec cette connexion";
            case "This version is too old, update it first": return lang == "ja" ? "バージョンが古すぎます。更新してください" : lang == "es" ? "Esta versión es demasiado antigua. Actualízala" : "Cette version est trop ancienne. Mettez-la à jour";
            case "Too many commands, the last ones were dropped": return lang == "ja" ? "コマンドが多すぎるため最後の操作を破棄しました" : lang == "es" ? "Demasiados comandos. Se descartaron los últimos" : "Trop de commandes. Les dernières ont été ignorées";
            case "Too many connections from this device": return lang == "ja" ? "このデバイスからの接続が多すぎます" : lang == "es" ? "Demasiadas conexiones de este dispositivo" : "Trop de connexions de cet appareil";
            case "Try again": return lang == "ja" ? "再試行" : lang == "es" ? "Reintentar" : "Réessayer";
            case "Turn the computer up to hear it": return lang == "ja" ? "コンピュータの音量を上げてください" : lang == "es" ? "Sube el volumen del ordenador" : "Montez le volume de l’ordinateur";
            case "Turned off on the computer": return lang == "ja" ? "コンピュータでオフにされました" : lang == "es" ? "Desactivado en el ordenador" : "Désactivé sur l’ordinateur";
            case "Two speakers, in sync": return lang == "ja" ? "2 台のスピーカーが同期しました" : lang == "es" ? "Dos altavoces sincronizados" : "Deux enceintes synchronisées";
            case "Unknown command": return lang == "ja" ? "不明なコマンド" : lang == "es" ? "Comando desconocido" : "Commande inconnue";
            case "Unmute it first": return lang == "ja" ? "先に消音を解除してください" : lang == "es" ? "Primero activa el sonido" : "Réactivez d’abord le son";
            case "Unnamed device": return lang == "ja" ? "名前のない機器" : lang == "es" ? "Dispositivo sin nombre" : "Appareil sans nom";
            case "Unnamed speaker": return lang == "ja" ? "名称未設定のスピーカー" : lang == "es" ? "Altavoz sin nombre" : "Enceinte sans nom";
            case "Use your phone as a remote": return lang == "ja" ? "スマートフォンで操作" : lang == "es" ? "Usar el teléfono como mando" : "Utiliser le téléphone comme télécommande";
            case "Volume": return lang == "ja" ? "音量" : lang == "es" ? "Volumen" : "Volume";
            case "Volume goes from 0 to 100": return lang == "ja" ? "音量は 0 から 100 までです" : lang == "es" ? "El volumen va de 0 a 100" : "Le volume va de 0 à 100";
            case "Wait for alignment to finish.": return lang == "ja" ? "同期の完了をお待ちください。" : lang == "es" ? "Espera a que termine la sincronización." : "Attendez la fin de la synchronisation.";
            case "Wait until alignment finishes before choosing speakers": return lang == "ja" ? "同期が完了してからスピーカーを選択してください" : lang == "es" ? "Espera a que termine la sincronización para elegir" : "Attendez la fin de la synchronisation avant de choisir";
            case "What it plays": return lang == "ja" ? "再生する音声" : lang == "es" ? "Qué reproduce" : "Son diffusé";
            case "Which speaker": return lang == "ja" ? "スピーカーを選択" : lang == "es" ? "Elegir altavoz" : "Choisir une enceinte";
            case "You are asked only once": return lang == "ja" ? "確認は初回のみです" : lang == "es" ? "Solo se pregunta una vez" : "Une seule autorisation suffit";
            case "buffer": return lang == "ja" ? "バッファ" : lang == "es" ? "búfer" : "mémoire tampon";
            case "capture": return lang == "ja" ? "音声取得" : lang == "es" ? "captura" : "capture";
            case "change the default speaker": return lang == "ja" ? "既定のスピーカーを変更" : lang == "es" ? "cambiar el altavoz predeterminado" : "changer l’enceinte par défaut";
            case "latency is 11025, 22050 or 66150": return lang == "ja" ? "latency は 11025、22050、66150 のいずれかです" : lang == "es" ? "latency debe ser 11025, 22050 o 66150" : "latency doit valoir 11025, 22050 ou 66150";
            case "link is 0 or 1": return lang == "ja" ? "linkは0または1です" : lang == "es" ? "link debe ser 0 o 1" : "link doit valoir 0 ou 1";
            case "list devices": return lang == "ja" ? "デバイス一覧" : lang == "es" ? "listar dispositivos" : "lister les appareils";
            case "microphone": return lang == "ja" ? "マイク" : lang == "es" ? "micrófono" : "micro";
            case "mute is 0 or 1": return lang == "ja" ? "muteは0または1です" : lang == "es" ? "mute debe ser 0 o 1" : "mute doit valoir 0 ou 1";
            case "no password": return lang == "ja" ? "パスワードをオフにします" : lang == "es" ? "sin contraseña" : "sans mot de passe";
            case "offset goes from -200 to 1500 ms": return lang == "ja" ? "offsetは−200～1500ミリ秒です" : lang == "es" ? "offset debe estar entre −200 y 1500 ms" : "offset doit être entre −200 et 1500 ms";
            case "on the same Wi-Fi. It works once": return lang == "ja" ? "コードを読み取ります。1回のみ有効です" : lang == "es" ? "en la misma red wifi. Solo funciona una vez" : "sur le même Wi-Fi. Code à usage unique";
            case "on the same network as this computer": return lang == "ja" ? "同じネットワークに接続してください" : lang == "es" ? "a la misma red que el ordenador" : "au même réseau que l’ordinateur";
            case "open ": return lang == "ja" ? "開く " : lang == "es" ? "abrir " : "ouvrir ";
            case "read the format": return lang == "ja" ? "形式を取得" : lang == "es" ? "leer el formato" : "lire le format";
            case "read the volume": return lang == "ja" ? "音量を取得" : lang == "es" ? "leer el volumen" : "lire le volume";
            case "rear is 0 or 1": return lang == "ja" ? "rearは0または1です" : lang == "es" ? "rear debe ser 0 o 1" : "rear doit valoir 0 ou 1";
            case "silence": return lang == "ja" ? "無音" : lang == "es" ? "silencio" : "silence";
            case "so a phone can’t find it": return lang == "ja" ? "スマートフォンから見つかりません" : lang == "es" ? "y el teléfono no puede encontrarlo" : "le téléphone ne peut pas le trouver";
            case "sound service": return lang == "ja" ? "オーディオサービス" : lang == "es" ? "servicio de audio" : "service audio";
            case "start ": return lang == "ja" ? "開始 " : lang == "es" ? "iniciar " : "démarrer ";
            case "through ": return lang == "ja" ? "経由 " : lang == "es" ? "mediante " : "via ";
            case "wants to control the sound here": return lang == "ja" ? "音声を操作しようとしています" : lang == "es" ? "quiere controlar el audio aquí" : "souhaite contrôler le son ici";
            case "wants to play sound here": return lang == "ja" ? "がここでの再生を求めています" : lang == "es" ? "quiere reproducir audio aquí" : "souhaite diffuser du son ici";
            case "{0} didn’t come back": return lang == "ja" ? "{0}が戻りませんでした" : lang == "es" ? "{0} no volvió a conectarse" : "{0} ne s’est pas reconnecté";
            case "{0} doesn’t let this computer play": return lang == "ja" ? "{0}がこのコンピュータの再生を拒否しました" : lang == "es" ? "{0} no permite reproducir desde este ordenador" : "{0} refuse la lecture depuis cet ordinateur";
            case "{0} dropped out": return lang == "ja" ? "{0}が切断されました" : lang == "es" ? "{0} se desconectó" : "{0} s’est déconnecté";
            case "{0} isn’t answering": return lang == "ja" ? "{0}が応答しません" : lang == "es" ? "{0} no responde" : "{0} ne répond pas";
            case "{0} joined with the code": return lang == "ja" ? "{0}がコードで接続しました" : lang == "es" ? "{0} se conectó con el código" : "{0} a rejoint avec le code";
            case "{0} ms apart": return lang == "ja" ? "ずれ {0} ミリ秒" : lang == "es" ? "Desfase de {0} ms" : "Écart de {0} ms";
            case "{0} not found": return lang == "ja" ? "{0}が見つかりません" : lang == "es" ? "No se encontró {0}" : "{0} introuvable";
            case "{0} took over": return lang == "ja" ? "{0}に切り替わりました" : lang == "es" ? "{0} tomó el control" : "{0} a pris le relais";
            case "{1} has stopped.": return lang == "ja" ? "{1}が停止しました。" : lang == "es" ? "{1} se detuvo." : "{1} s’est arrêté.";
            default: return text;
        }
    }
    /// 写在屏幕正中的，一句一行，用 | 分开；{0} {1} 是名字。先拆行再填名字：名字是别人起的，里面写什么都多不出一行
    static string[] L(string zh, string en, params string[] names) { string lang = tongue; return Array.ConvertAll((lang == "zh" ? zh : en).Split('|'), delegate(string s) { return Regex.Replace(Translate(s, lang), @"\{(\d)\}", delegate(Match m) { return names[m.Groups[1].Value[0] - '0']; }); }); }
    /// 设备的名字加引号
    public static string Q(string name) { return Zh || tongue == "ja" ? "「" + name + "」" : "\u201C" + name + "\u201D"; }

    public static string App { get { return W("同响", "ZoscSync"); } }
    public static string Here { get { return W("这台电脑", "This computer"); } }
    // 状态
    public static string Off { get { return W("关着", "Off"); } }
    public static string OffNote { get { return W("声音只从电脑音箱出", "Only the computer\u2019s speakers play"); } }
    public static string Drift { get { return W("正在对齐", "Getting in step"); } }
    public static string Soon { get { return W("大概几秒", "Takes a few seconds"); } }
    public static string Slow { get { return W("有点慢，再等等", "Slower than usual, hold on"); } }
    public static string On { get { return W("两个音箱，齐了", "Two speakers, in sync"); } }
    public static string Apart(string ms) { return Format("差 {0} 毫秒", "{0} ms apart", ms); }
    public static string From(string name) { return Format("{0}的声音", "Playing from {0}", Q(name)); }
    public static string Silent { get { return W("放首歌就能听到", "Play something to hear it"); } }
    public static string Hushed { get { return W("都静音了", "Both are muted"); } }
    public static string HushedNote { get { return W("把电脑音箱往上拖就有声", "Turn the computer up to hear it"); } }
    public static string Back { get { return W("断了，正在接回来", "Connection lost, getting it back"); } }
    public static string NoAnswer(string pod) { return Format("{0}没回应", "{0} isn’t answering", pod == "" ? Other : Q(pod)); }
    // 打开以后还没响过的时候：在找，在连
    public static string Seek(string pod) { return pod == "" ? W("正在找音箱", "Looking for speakers") : Format("正在找{0}", "Looking for {0}", Q(pod)); }
    public static string SeekNote { get { return W("给它通上电，和这台电脑连同一个网", "Plug it in, on the same network as this computer"); } }
    public static string Trying { get { return W("没放出来，正在再试", "It did not play, trying again"); } }
    // 按钮
    public static string Start { get { return W("一起响", "Play together"); } }
    public static string Stop { get { return W("停下", "Stop"); } }
    public static string Again { get { return W("再试一次", "Try again"); } }
    public static string Only { get { return W("先只用电脑音箱", "Only the computer for now"); } }
    public static string Pick { get { return W("换一个音箱", "Choose another speaker"); } }
    // 音箱条、歌
    public static string Pc { get { return W("电脑音箱", "Computer"); } }
    public static string Other { get { return W("另一个音箱", "The other speaker"); } }
    public static string NoPods { get { return W("没找到别的音箱", "No other speaker found"); } }
    public static string Link { get { return W("音量一起调", "Link volumes"); } }
    public static string Linked { get { return W("拖一条，全部一起动", "Drag one, all of them move"); } }
    public static string Unlinked { get { return W("各调各的", "Each on its own"); } }
    public static string NoSong { get { return W("没在放歌", "Nothing is playing"); } }
    public static string Playing { get { return W("正在放", "Playing"); } }
    public static string Prev { get { return W("上一首", "Previous"); } }
    public static string Next { get { return W("下一首", "Next"); } }
    public static string Play { get { return W("播放", "Play"); } }
    public static string Pause { get { return W("暂停", "Pause"); } }
    // 详情、设置
    public static string Settings { get { return W("设置", "Settings"); } }
    public static string GoBack { get { return W("返回", "Back"); } }
    public static string Mute { get { return W("静音", "Mute"); } }
    public static string MuteNote { get { return W("已选的音箱一起静音", "Mute all selected speakers"); } }
    public static string Which { get { return W("用哪个音箱", "Which speaker"); } }
    public static string Search { get { return W("再找一次", "Search again"); } }
    public static string Searching { get { return W("正在找…", "Searching\u2026"); } }
    public static string Role { get { return W("放什么", "What it plays"); } }
    public static string[] Roles { get { return L("一样的声音|放在身后", "The same|Behind you"); } }
    public static string[] RoleNotes { get { return L("和电脑音箱放一样的声音|适合摆在你背后：人声留在前面，它放伴奏和回响", "The same sound as the computer|For a speaker behind you: voices stay in front, it plays the music around them"); } }
    public static string Align { get { return W("早晚", "Delay"); } }
    public static string AlignNote { get { return W("听着有回声就拖，拖到听不出两声为止", "Hear an echo? Drag until it is one sound"); } }
    public static string Calibrate { get { return W("让电脑自己听、自己对齐", "Let the computer listen and align"); } }
    public static string CalibrateNote { get { return W("两边会各响几声，大约十秒", "Both will make a few sounds, for about ten seconds"); } }
    /// 校准的结果。主机说得更细的话就用它的
    public static string Aligned(bool ok, string raw) { return raw != "" ? raw : ok ? W("对齐了", "In step again") : W("没对齐成", "That did not work. It needs a microphone and a quiet room"); }
    public static string Auto { get { return W("回到自动", "Back to automatic"); } }
    public static string Ms(int v) { return (v > 0 ? "+" : v < 0 ? "-" : "") + Math.Abs(v) + W(" 毫秒", " ms"); }
    public static string Delay { get { return W("整体延迟", "Overall delay"); } }
    public static string[] Delays { get { return L("短|普通|长", "Short|Normal|Long"); } }
    public static string Language { get { return W("语言", "Language"); } }
    public static string[] Languages { get { return new[] { W("跟随系统", "Automatic"), "简体中文", "English", "日本語", "Español", "Français" }; } }
    // 手机遥控、允许
    public static string Remote { get { return W("用手机遥控", "Use your phone as a remote"); } }
    public static string CodeInactive { get { return W("原来的二维码已失效", "This code is no longer valid"); } }
    public static string RefreshCode { get { return W("刷新二维码", "Get a new code"); } }
    public static string[] ScanNote { get { return L("用手机的相机扫一下，|手机和电脑连同一个 Wi-Fi。|这个码只能用一次", "Scan it with your phone\u2019s camera,|on the same Wi-Fi. It works once"); } }
    public static string TypeNote(string url) { return W("也可以在浏览器里打开 ", "Or open this in a browser: ") + url; }
    public static string[] NoNet { get { return L("电脑没连上家里的网，|手机找不到它", "The computer is not on your home network,|so a phone can\u2019t find it"); } }
    public static string[] PortTaken { get { return L("网页遥控的端口被占用，|正在自动重试…", "Another program uses the port of the web remote.|Retrying automatically…"); } }
    public static string Devices { get { return W("允许过的设备", "Allowed devices"); } }
    public static string NoDevices { get { return W("还没有", "None yet"); } }
    public static string Remove { get { return W("不再允许", "Remove"); } }
    public static string AskNew { get { return W("有新设备来时问我", "Ask me about new devices"); } }
    public static string AskNewNote { get { return W("关了就谁也不让进，扫码的除外", "Off: nobody new gets in, except with the code"); } }
    /// 想放声音的，和只遥控的，问的不是一件事
    public static string AskWhat(bool sound) { return sound ? W("想用这台电脑放声音", "wants to play sound here") : W("想遥控这台电脑的声音", "wants to control the sound here"); }
    public static string[] AskNote { get { return L("两边号码一样，再点允许。|这台设备以后不用再点", "Allow it if both show the same number.|You are asked only once"); } }
    public static string Allow { get { return W("允许", "Allow"); } }
    public static string Deny { get { return W("不允许", "Don\u2019t allow"); } }
    /// 还没点，它就不等了。late：90 秒没人点
    public static string[] Gone(bool late) { return late ? L("等太久，它不等了。|在那台设备上再连一次，就会再问", "It has stopped waiting.|Connect again there, and this asks again") : L("对方已经离开", "It\u2019s no longer waiting"); }
    public static string Ok { get { return W("好", "OK"); } }
    public static string Joined(string name) { return Format("{0}扫码连上了", "{0} joined with the code", Q(name)); }
    public static string JoinedNote(string ip) { return Format("地址 {0}。不是你的就去「允许过的设备」里拿掉", "From {0}. Not yours? Remove it under Allowed devices", ip); }
    // 托盘
    public static string Open { get { return W("打开", "Open"); } }
    public static string Quit { get { return W("退出", "Quit"); } }
    public static string Still { get { return W("同响还开着", "ZoscSync is still running"); } }
    public static string StillNote { get { return W("在右下角的托盘里，点它就打开。要关掉就右键点它，选「退出」", "It is in the tray, next to the clock. Click it to open, right-click it to quit"); } }
    /// 端口被别的程序占着：两个都占了，只占了手机那个，只占了网页那个
    public static string Ports(bool apps, bool web) { return apps && web ? W("端口被别的程序占着，手机和网页连不上这台电脑", "Another program uses the ports, phones and browsers can\u2019t reach this computer") : apps ? W("端口 8791 被别的程序占着，手机和 Mac 的 App 连不上", "Another program uses port 8791, the apps can\u2019t reach this computer") : W("端口 8788 被别的程序占着，网页遥控用不了", "Another program uses port 8788, the web remote is off"); }

    /// 放不下去的原因：第一句说出了什么事，后面说接下来会怎样或该做什么。code 见 docs/protocol.md 的 trouble。
    /// pod：选的那个的名字；ended：跟着停掉的是谁的声音；trying：还在自己试（不试了就别说「会自己接上」）
    public static string[] Trouble(string code, string pod, string source, string ended, bool trying, bool played, string raw, bool useSpeaker = true) {
        string who = pod == "" ? Other : Q(pod), still = source != "" ? W("声音先停着。", "The sound is on hold.") : ended != "" ? W("{1}的声音停了。", "{1} has stopped.") : !useSpeaker ? W("没有选择电脑音箱。", "Computer speakers are not selected.") : W("电脑音箱还在响。", "The computer keeps playing."), s = Q(ended);
        // 手机的声音已经跟着停了：这边按再试，放的是电脑自己的，得去那台设备上重新开始
        string power = ended != "" ? W("给它通上电，再去那台设备上重新开始", "Check its power, then start again on that device") : W("看看它通着电没有，再试一次", "Check that it has power, then try again"), net = ended != "" ? power : W("给它通上电，连同一个网，再试一次", "Check its power and network, then try again");
        switch (code) {
            case "homepod_missing": return pod == "" ? L("没找到别的音箱|给音箱通上电，|和这台电脑连同一个网", "No other speaker found|Plug the speaker in,|on the same network as this computer")
                : trying ? L("没找到{0}|" + still + "|给它通上电，连同一个网，就会自己接上", "{0} not found|" + still + "|It joins in once it is on the same network", who, s) : L("没找到{0}|" + still + "|" + net, "{0} not found|" + still + "|" + net, who, s);
            case "homepod_lost": return trying ? played ? L("{0}掉线了|" + still + "|它回来就会自己跟上", "{0} dropped out|" + still + "|It joins in again when it\u2019s back", who, s) : L("连不上{0}|" + still + "|它一回应就会接上", "Can\u2019t reach {0}|" + still + "|It joins in as soon as it answers", who, s)
                : played ? L("{0}没有回来|" + still + "|" + power, "{0} didn\u2019t come back|" + still + "|" + power, who, s) : L("连不上{0}|" + still + "|" + power, "Can\u2019t reach {0}|" + still + "|" + power, who, s);
            case "homepod_refused": return L("{0}不让这台电脑放|在 iPhone 的「家庭」App 里，|打开家庭设置里的「扬声器与电视」，|选「同一网络中的任何人」，不要密码", "{0} doesn\u2019t let this computer play|In the Home app: Home Settings, Speakers & TV.|Choose Anyone On the Same Network,|no password", who, s);
            case "speaker_missing": return L("电脑没有音箱|把音箱或耳机接到电脑上", "The computer has no speaker|Connect speakers or headphones to it");
            case "speaker_lost": return L("电脑的音箱断开了|重新插一下，或者换一个", "The computer\u2019s speaker is gone|Plug it in again, or choose another one");
            case "no_capture": return L("拿不到电脑自己的声音|要装 Steam 和它的虚拟声卡。|手机和 Mac 的声音不受影响", "Can\u2019t get at the computer\u2019s own sound|It needs the Steam Streaming Speakers.|Sound from phones and Macs still works");
            case "signed_out": return L("电脑还没有登录|在电脑前登录一下", "Nobody is signed in on the computer|Sign in there first");
            case "late": return L("电脑忙得顿了一下|正在重新对齐", "The computer was too busy for a moment|Getting in step again");
            default: return raw != "" ? new[] { W("没放出来", "It did not play"), raw } : L("没放出来", "It did not play");
        }
    }
}
