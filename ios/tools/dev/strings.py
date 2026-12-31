"""English is the key, Chinese is written here. Produces the string catalogs. usage: strings.py <ios folder>"""
import json, sys, os
root = sys.argv[1]
ZH = {
# problems: what happened. What design/words.md has is copied from there
'No network': '没有网络',
'The local network is blocked': '看不到本地网络',
'Looking for the computer': '正在找电脑',
'Looking for “%@”': '正在找「%@」',
'“%@” isn’t there': '没找到「%@」',
'No computer found': '没找到电脑',
'Connecting to “%@”': '正在连「%@」',
'ZoscSync isn’t open on “%@”': '「%@」上的同响没开',
'Can’t reach “%@”': '连不上「%@」',
'“%@” turned this device away': '「%@」不接受这台设备的连接',
'Click Allow on the computer': '去电脑上点「允许」',
'The computer is asking about another device': '电脑正在问别的设备能不能进',
'Nobody clicked Allow': '电脑上没人点允许',
'Someone clicked Don’t allow': '电脑上点了「不允许」',
'The computer has stopped asking': '电脑先不问了',
'The computer takes no new devices': '那台电脑不收新设备',
'Another device took over': '别的设备接过去放了',
'The computer couldn’t play': '电脑那边放不了',
'The computer hung up': '电脑那边断开了',
'ZoscSync on “%@” is too old': '「%@」上的同响太旧',
'This app is too old': '这个 App 太旧',
'Lost “%@”': '跟「%@」断开了',
# problems: what next
'It may be asleep, or on another network. It reconnects by itself when it’s back': '它可能睡着了，或者换了网。回来就会自己接上',
'It may be asleep, without ZoscSync open, or on another network': '它可能睡着了，同响没开，或者换了网',
'Both have to be on your home network, or both on Tailscale': '两边要在同一个家里的网上，或者都连着 Tailscale',
'The search goes on once you are online': '连上就会自己接着找',
'Turn on Local Network for ZoscSync in Settings, then come back': '在「设置」里给同响打开「本地网络」，回来就行',
'Open ZoscSync on the computer, on the same Wi-Fi': '在电脑上打开同响，和它连同一个 Wi-Fi',
'Is ZoscSync open on it? Are both on the same Wi-Fi?': '电脑上的同响开着吗？两边是不是同一个 Wi-Fi？',
'Open it there and this connects by itself': '在那台电脑上打开，这边会自己接上',
'It shows the same number. It asks only once': '电脑上是同一个号码。只问这一次',
'One moment, this one is next': '等一下，下一个就是这台',
'The computer is locked': '电脑锁着', 'Unlock it, and it asks about this device': '解锁以后，它就会问要不要让这台设备连',
'Something fills the computer’s screen': '电脑正在全屏', 'It asks about this device as soon as that is over': '退出全屏以后，它就会问要不要让这台设备连',
'The computer will ask in a moment': '电脑等一下就会问', 'When it does, click Allow there': '到时候在电脑上点「允许」',
'Someone has to click it there. If it doesn’t ask, wait a minute': '要有人在电脑上点一下。电脑没再问，就过一分钟再试',
'Wait a minute, ask again, and click Allow there': '过一分钟再问，到电脑上点「允许」',
'Go to the computer, then ask again': '走到电脑跟前，再问一次',
'It asked too often without an answer. Wait ten minutes, then ask again': '问了好几次都没人理。过十分钟再问',
'Turn on “Ask me about new devices” in ZoscSync on the computer': '在电脑的同响里，打开「有新设备来时问我」',
'One device plays at a time': '一次只放一台设备的声音',
'Connect again whenever you like': '想用的时候再连',
'Update it there, then try again': '在那台电脑上更新，再试一次',
'Get the new version from the App Store': '去 App Store 更新', 'Open the App Store': '打开 App Store',
# sending: why it ended
'Open ZoscSync first and pick a computer': '先打开同响，选好电脑',
'Open ZoscSync, then click Allow on the computer': '先打开同响，再去电脑上点「允许」',
'The computer didn’t let this device in': '电脑没让这台设备进去',
'The computer stopped playing': '电脑那边停了',
'The computer couldn’t play the sound': '电脑那边放不了',
'The computer and this device have different versions of ZoscSync. Update both': '两边的同响版本对不上，都更新一下',
'There was nothing to hear for a long time, so it stopped': '很久没有声音，自己停了',
'Can’t reach “%@” any more': '连不上「%@」了',
'Turn on Local Network for ZoscSync in Settings': '去「设置」里给同响打开「本地网络」',
'Stopped. iOS also stops it when the screen locks': '停了。一锁屏，系统也会停掉它',
# demo and pictures
'Demo computer': '演示电脑', 'Two Waves': '两道波', 'In Step': '合拍', 'Slow Tide': '慢潮', 'Demo Orchestra': '演示乐团', 'Demo Trio': '演示三重奏',
'Desk speakers': '桌面音箱', 'Headphones': '耳机', 'Living room': '客厅', 'Bedroom': '卧室', 'Study PC': '书房', 'Studio Mac': '工作室 Mac',
'A demo, nothing here makes a sound': '这是演示，不会出声', 'End demo': '结束演示',
# buttons
'Settings': '设置', 'Type an address': '输入地址', 'Open Settings': '打开设置', 'Try again': '再试一次', 'Try now': '现在再试', 'Cancel': '取消', 'Ask again': '再问一次', 'Connect again': '重新连上', 'Search again': '再找一次',
'Look around without a computer': '没有电脑，先看看样子', 'Use another computer': '换一台电脑', 'Connect': '连接', 'Connecting…': '正在连…', 'Start': '开始', 'Stop': '停下', 'Play': '播放', 'Pause': '暂停', 'Close': '关闭', 'More': '更多',
'Switches to another computer': '换一台电脑', 'Only the computer for now': '先只用电脑音箱',
'Which computer are the speakers connected to?': '音箱接在哪台电脑上？',
# the remote
'Connection lost, getting it back': '断了，正在接回来', 'Off': '关着', 'Getting in step': '正在对齐', 'Getting in step…': '正在对齐…', 'Two speakers, in sync': '两个音箱，齐了',
'Only the computer’s speakers play': '声音只从电脑音箱出', 'Less than 0.1 ms apart': '差不到 0.1 毫秒', '%@ ms apart': '差 %@ 毫秒',
'Takes a few seconds': '大概几秒', 'Slower than usual, hold on': '有点慢，再等等', 'Both are muted': '都静音了', 'Turn the computer up to hear it': '把电脑音箱往上拖就有声', 'Play something to hear it': '放首歌就能听到',
# why it doesn't play: the same as in the computer's own window, windows/sync/Words.cs
'The sound is on hold.': '声音先停着。', 'The computer keeps playing.': '电脑音箱还在响。', '“%@” has stopped.': '「%@」的声音停了。',
'Check that it has power, then try again': '看看它通着电没有，再试一次', 'Check its power, then start again on that device': '给它通上电，再去那台设备上重新开始', 'Check its power and network, then try again': '给它通上电，连同一个网，再试一次',
'“%@” not found': '没找到「%@」', 'It joins in once it is on the same network': '给它通上电，连同一个网，就会自己接上',
'“%@” dropped out': '「%@」掉线了', 'It joins in again when it’s back': '它回来就会自己跟上', 'It joins in as soon as it answers': '它一回应就会接上', '“%@” didn’t come back': '「%@」没有回来',
'“%@” doesn’t let the computer play': '「%@」不让电脑放', 'In the Home app: Home Settings, Speakers & TV. Choose Anyone On the Same Network, no password': '在「家庭」App 里打开家庭设置里的「扬声器与电视」。选「同一网络中的任何人」，不要密码',
'The computer has no speaker': '电脑没有音箱', 'Connect speakers or headphones to it': '把音箱或耳机接到电脑上', 'The computer’s speaker is gone': '电脑的音箱断开了', 'Plug it in again, or choose another one': '重新插一下，或者换一个',
'Can’t get at the computer’s own sound': '拿不到电脑自己的声音', 'This device can still play. The computer says what is missing': '这台设备的声音照样能放。缺什么，电脑上写着',
'Nobody is signed in on the computer': '电脑还没有登录', 'Sign in there first': '在电脑前登录一下', 'The computer was too busy for a moment': '电脑忙得顿了一下', 'Getting in step again': '正在重新对齐',
'It did not play': '没放出来', 'Trying again': '正在再试', 'Try again, or look at the computer': '再试一次，或者去电脑上看看',
'No answer. Tap to try again': '没回应，点一下再试', 'No answer. Tap to choose another one': '没回应，点一下换一个', 'Looking for it…': '正在找…', 'No answer yet': '还没回应',
# the first seconds, when it may still be over in a moment
'Looking for speakers': '正在找音箱', 'Plug it in, on the same network as the computer': '给它通上电，和电脑连同一个网', '“%@” isn’t answering': '「%@」没回应', 'It did not play, trying again': '没放出来，正在再试', 'No other speaker found': '没找到别的音箱',
# the volumes together
'Link volumes': '音量一起调', 'Drag one, all of them move': '拖一条，全部一起动', 'Each on its own': '各调各的',
'Additional speakers': '更多音箱', 'No other speakers available': '暂时没有其他音箱',
'Use this device as a speaker': '把本机也作为音箱',
'Playing on this device': '本机正在播放',
'Select this device on the source. Keep ZoscSync open.': '在音源端勾选本机，请保持同响在前台。',
'Choose an audio file': '选择音频文件',
'Choose speakers before playing. Keep ZoscSync open.': '先勾选音箱，再播放。请保持同响在前台。',
'Pause file': '暂停文件', 'Play file': '播放文件',
'Could not join. Check the built-in speaker and the computer.': '加入失败，请检查内置扬声器和电脑的连接。',
'Stop playback before opening an audio file.': '请先停止播放，再打开音频文件。',
'Could not play this file. Check the file and selected speakers.': '无法播放，请检查文件和所选音箱。',
'Choose one or more. When this device stops sending sound, the selection clears.': '可以选多台。这台设备停止传声音后，下次要重新选。',
'Only the device sending sound can change these speakers': '只有正在传声音的设备能调这些音箱',
'The computer rejected that setting': '电脑不接受这个设置',
'Check the selected speakers in ZoscSync before starting': '请先在同响里确认勾选的音箱',
'Check the selected speakers before starting': '请先确认勾选的音箱',
'Wait for alignment to finish before changing speakers': '对齐结束后再选音箱',
'Speaker selection confirmed': '电脑已确认音箱选择', 'Waiting for the computer to confirm': '等电脑确认',
'Use the checked speakers': '确认使用已勾选的音箱', 'Not selected': '未勾选', 'Choose where to play': '勾选要用的音箱',
'All selected speakers': '所有勾选的音箱', 'No speakers selected': '还没选音箱',
'HomePod only': '只用 HomePod', 'HomePod and other speakers': 'HomePod 和其他音箱',
'Computer and other speakers': '电脑音箱和其他音箱',
'Update ZoscSync on that computer to see if both are in sync': '那台电脑上的同响更新一下，才看得到齐没齐',
'Play together': '一起响', 'Playing from “%@”': '「%@」的声音', 'Nothing is playing': '没在放歌', 'Playing': '正在放', 'Previous song': '上一首', 'Next song': '下一首',
'Computer': '电脑音箱', 'Computer speakers': '电脑音箱', 'Muted': '静音', 'Mute': '静音', 'Both speakers at once': '两个音箱一起', 'The computer couldn’t do that': '电脑没做成', 'That speaker is gone': '那个音箱不见了', 'ZoscSync on the computer is too old for that': '电脑上的同响太旧，做不了这个',
# one speaker
'Which speaker': '用哪个音箱', 'Echo': '回声', 'Hear an echo? Drag until it is one sound': '听着有回声就拖，拖到听不出两声为止', 'Play something first, then you hear what you are doing': '先一起响起来，边听边调',
'Back to automatic': '回到自动', 'Let the computer listen and align': '让电脑自己听、自己对齐', 'Align now?': '现在对齐吗？', 'The computer is listening, keep the room quiet': '电脑正在听，屋里安静一点', 'Aligned': '对齐好了', 'That didn’t work. Try again when the room is quieter': '没对齐成，屋里安静一点再试',
'The computer’s speakers and the HomePod play a few short tones while the computer’s microphone listens. A quiet room helps': '电脑音箱和 HomePod 会各响几声，电脑的麦克风在旁边听。屋里安静一点更准',
'It plays': '放什么', 'The same': '一样的声音', 'Behind you': '放在身后', 'The same sound as the computer': '和电脑音箱放一样的声音', 'For a speaker behind you: voices stay in front, it plays the music around them': '适合摆在你背后：人声留在前面，它放伴奏和回响',
'Overall delay': '整体延迟', 'Short': '短', 'Normal': '普通', 'Long': '长', 'Language': '语言',
'ms': '毫秒', 'Delay': '早晚',
# settings
'This device is called': '这台设备叫', 'The computer shows this name when it asks whether to allow this device': '电脑问要不要允许的时候，显示这个名字',
'Version': '版本', 'ZoscSync talks only to your own computer. No account, no ads, no tracking': '同响只跟你自己的电脑说话。不用注册，没有广告，不收集信息',
'That isn’t an address. It looks like 192.168.1.20 or my-pc.local': '这不像地址。地址长这样：192.168.1.20 或 my-pc.local',
'ZoscSync on the computer shows it. Away from home, use its Tailscale address': '电脑上的同响里能看到。在外面就填它的 Tailscale 地址',
# sending
'Sound of this phone': '这台手机的声音', 'Sound of this iPad': '这台 iPad 的声音', 'Play the sound of this phone': '放这台手机的声音', 'Play the sound of this iPad': '放这台 iPad 的声音', 'Needs a real computer': '要连上真的电脑', 'Music, videos, games': '音乐、视频、游戏都行',
'Click Allow on the computer, number %@': '去电脑上点「允许」，号码 %@',
'Nothing to hear. Apple Music and others won’t share it': '没有声音。有的 App 不给，Apple Music 就是',
'Stops when the screen locks. Volume down: only the speakers play': '锁屏就会停。把音量调到最小，就只剩音箱响',
# privacy
'Privacy': '隐私',
'ZoscSync does not collect, store or share anything about you.': '同响不收集、不保存、不分享你的任何信息。',
'It connects to the computer you choose and to nothing else. That computer gets the buttons you press, the name you gave this device, and a random number by which it knows the device again.': '它只连你自己选的那台电脑，别的都不连。那台电脑会收到：你按了什么、你给这台设备起的名字、一串用来认出它的随机数字。',
'When you play the sound of this device on the speakers, that computer also gets the sound. It is not recorded. iOS hands over the picture on the screen as well; it is dropped at once and never leaves this device.': '你用音箱放这台设备的声音时，那台电脑还会收到声音。声音不会录下来。系统会把屏幕画面一起交过来，我们当场丢掉，画面从不离开这台设备。',
'The connection to the computer is not encrypted. Use it on a network you trust.': '跟电脑之间没有加密，只在你信得过的网络里用。',
'There are no servers of ours, no accounts, no ads, no statistics and no code from others in this app.': '我们没有服务器。App 里没有账号，没有广告，没有统计，也没有别家的代码。',
# widgets, controls, Siri
'The computer didn’t answer': '电脑没回话', 'Play or pause': '播放或暂停', 'Plays or pauses the music on your computer.': '让电脑上的歌播放或暂停。',
'Skips to the next song on your computer.': '电脑上切到下一首。', 'Goes back one song on your computer.': '电脑上切回上一首。', 'Plays the computer’s sound on its speakers and the HomePod together.': '电脑的声音从电脑音箱和 HomePod 一起出来。',
'On': '打开', 'Speaker': '音箱', 'HomePod': 'HomePod', 'Set volume': '调音量', 'Sets how loud the HomePod or the computer’s speakers are.': '调 HomePod 或电脑音箱的音量。', 'Volume': '音量',
'What’s playing': '在放什么', 'Tells which song is playing on your computer.': '说出电脑上正在放哪首歌。',
'Remote': '遥控', 'Play, pause and skip the music on your computer.': '在桌面上让电脑播放、暂停、切歌。', 'Open the app to pick a computer': '打开 App 选电脑', 'Tap to see what it plays': '点一下看在放什么', 'Open the app, then click Allow on the computer': '打开 App，再去电脑上点「允许」', 'Update': '更新', 'No answer': '没回话',
'Both': '一起响', 'Both together': '两边一起响', 'Computer only': '只有电脑',
'Set ${speaker} to ${percent}%': '把 ${speaker} 调到 ${percent}%',
}
# only in the separate app under Output/; whatever it shares with the big one is taken from above
OUT = {
'Every app can play on it now, without this one being open': '哪个 App 都能往上放，不用再打开这个',
'“%@” is in the list of speakers': '「%@」已经在音箱列表里了',
'From now on': '以后这样用', 'Play something': '先放点声音', 'Open Control Center and touch the list of speakers': '打开控制中心，点选音箱的按钮', 'Choose “%@”': '选「%@」',
'Good to know': '记着这几件', 'It goes on with the screen locked, and the volume buttons work for the speakers.': '锁屏也接着放，音量键调的就是音箱。',
'While a video is on the screen iOS often refuses. Pause it, choose the computer, and play on.': '屏幕上正放着视频时，系统常常连不上。先暂停，选好电脑，再接着放。',
'Most games keep their sound to themselves.': '大多数游戏的声音过不来。', 'You don’t need to open this app again, but don’t delete it.': '这个 App 不用再打开，但别删。',
'The versions don’t match': '两边的版本对不上', 'Update ZoscSync on the computer and this app': '电脑上的同响和这个 App 都更新一下',
}
SHARED = ['Click Allow on the computer', 'It shows the same number. It asks only once', 'Looking for the computer', 'Open ZoscSync on the computer, on the same Wi-Fi', 'No network', 'The search goes on once you are online', 'The local network is blocked', 'Turn on Local Network for ZoscSync in Settings, then come back',
          'Nobody clicked Allow', 'Someone has to click it there. If it doesn’t ask, wait a minute', 'Can’t reach “%@”', 'It may be asleep, without ZoscSync open, or on another network', 'Which computer are the speakers connected to?', 'Open Settings', 'Try again', 'Delay', 'ms', 'Muted', 'More', 'Getting in step…']
def cat(table):
    return {'sourceLanguage': 'en', 'version': '1.0', 'strings': {k: {'extractionState': 'manual', 'localizations': {'en': {'stringUnit': {'state': 'translated', 'value': k}}, 'zh-Hans': {'stringUnit': {'state': 'translated', 'value': v}}}} for k, v in sorted(table.items())}}
def plist(table):
    return {'sourceLanguage': 'en', 'version': '1.0', 'strings': {k: {'extractionState': 'manual', 'localizations': {l: {'stringUnit': {'state': 'translated', 'value': v}} for l, v in t.items()}} for k, t in sorted(table.items())}}
def write(p, d):
    p = os.path.join(root, p)
    if not os.path.isdir(os.path.dirname(p)): return
    # New translations and manually maintained keys live in the Xcode catalogs.
    # Refresh the two source languages without erasing other editors' work.
    if os.path.isfile(p):
        with open(p, encoding='utf8') as f: existing = json.load(f)['strings']
        for key, entry in existing.items():
            dest = d['strings'].setdefault(key, entry)
            for lang, unit in entry.get('localizations', {}).items():
                dest['localizations'].setdefault(lang, unit)
    with open(p, 'w', encoding='utf8') as f:
        f.write(json.dumps(d, ensure_ascii=False, indent=2, separators=(',', ' : ')) + '\n')
if __name__ == '__main__':
    write('Shared/Localizable.xcstrings', cat(ZH))
    name = {'CFBundleDisplayName': {'en': 'ZoscSync', 'zh-Hans': '同响'}, 'CFBundleName': {'en': 'ZoscSync', 'zh-Hans': '同响'}}
    write('OscSync/InfoPlist.xcstrings', plist({**name, 'NSLocalNetworkUsageDescription': {'en': 'ZoscSync finds the computer your speakers are connected to, and sends it sound and commands.', 'zh-Hans': '同响要在你的网络里找到接着音箱的那台电脑，把声音和命令传给它。'}}))
    write('Broadcast/InfoPlist.xcstrings', plist(name))
    write('OscSync/AppShortcuts.xcstrings', plist({'Play or pause with ${applicationName}': {'en': 'Play or pause with ${applicationName}', 'zh-Hans': '用${applicationName}播放或暂停'}, 'Next song with ${applicationName}': {'en': 'Next song with ${applicationName}', 'zh-Hans': '用${applicationName}切到下一首'}, 'What’s playing on ${applicationName}': {'en': 'What’s playing on ${applicationName}', 'zh-Hans': '${applicationName}在放什么'}}))
    write('Widgets/InfoPlist.xcstrings', plist(name))
    write('Output/App/Localizable.xcstrings', cat({**OUT, **{k: ZH[k] for k in SHARED}}))
    print(len(ZH), 'strings')
