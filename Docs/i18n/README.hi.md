<p align="center">
  <img src="../images/og-image.webp" alt="MacMix — आपके Mac की हर आवाज़, MacMix में। macOS मेनू बार के लिए नेटिव मिक्सर: सिस्टम वॉल्यूम, आउटपुट और इनपुट डिवाइस, और हर ऐप की आवाज़।" width="100%">
</p>

<p align="center">
  <a href="https://github.com/ljmng7/MacMix/releases/latest"><img src="https://img.shields.io/github/v/release/ljmng7/MacMix?label=release&color=7A5CFA" alt="Latest release"></a>
  <a href="https://github.com/ljmng7/MacMix/stargazers"><img src="https://img.shields.io/github/stars/ljmng7/MacMix?style=flat&color=F5B301&logo=github" alt="GitHub stars"></a>
  <a href="https://github.com/ljmng7/MacMix/releases"><img src="https://img.shields.io/github/downloads/ljmng7/MacMix/total?color=2F80ED" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-14.4%2B-111111?logo=apple&logoColor=white" alt="macOS 14.4+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift, SwiftUI">
  <a href="../../LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-3DA639" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://x.com/jazminli57"><img src="https://img.shields.io/badge/Follow-%40jazminli57-000000?logo=x&logoColor=white" alt="Follow @jazminli57 on X"></a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/197969?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-197969" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/197969/daily?language=Swift" alt="ljmng7%2FMacMix | Trendshift" width="250" height="55"/></a>
</p>

<p align="center">
  <a href="../../README.md">English</a> · <a href="README.zh-Hans.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.es.md">Español</a> · <a href="README.it.md">Italiano</a> · <a href="README.pt-BR.md">Português (Brasil)</a> · <a href="README.ru.md">Русский</a> · <a href="README.ar.md">العربية</a> · <b>हिन्दी</b> · <a href="README.id.md">Bahasa Indonesia</a> · <a href="README.th.md">ไทย</a> · <a href="README.vi.md">Tiếng Việt</a> · <a href="README.tr.md">Türkçe</a> · <a href="README.nl.md">Nederlands</a> · <a href="README.pl.md">Polski</a>
</p>

<p align="center">
  <a href="https://github.com/ljmng7/MacMix/releases/latest/download/MacMix.dmg">
    <img src="https://img.shields.io/badge/macOS_%E0%A4%95%E0%A5%87_%E0%A4%B2%E0%A4%BF%E0%A4%8F_%E0%A4%A1%E0%A4%BE%E0%A4%89%E0%A4%A8%E0%A4%B2%E0%A5%8B%E0%A4%A1_%E0%A4%95%E0%A4%B0%E0%A5%87%E0%A4%82-MacMix.dmg-111111?style=for-the-badge&logo=apple&logoColor=white&labelColor=7A5CFA" alt="macOS के लिए MacMix डाउनलोड करें">
  </a>
</p>

<p align="center">
  <a href="#सुविधाएँ">सुविधाएँ</a> ·
  <a href="#ओपन-सोर्स-और-distribution">ओपन सोर्स और Distribution</a> ·
  <a href="#इंस्टॉल-करें">इंस्टॉल करें</a> ·
  <a href="#गोपनीयता">गोपनीयता</a> ·
  <a href="#सोर्स-से-बिल्ड-करें">सोर्स से बिल्ड करें</a> ·
  <a href="#macmix-का-समर्थन-करें">समर्थन</a> ·
  <a href="#लाइसेंस-और-ट्रेडमार्क">लाइसेंस</a>
</p>

---

> [!CAUTION]
> सोर्स से बिल्ड करने के लिए Xcode 26 या उससे नया चाहिए; Xcode 27 की सलाह दी जाती है। Xcode 16 और उससे पुराने संस्करण MacMix को बिल्ड नहीं कर सकते। देखें: [सोर्स से बिल्ड करें](#सोर्स-से-बिल्ड-करें)।

## MacMix क्यों

macOS आपको एक ही वॉल्यूम स्लाइडर देता है। MacMix बाक़ी सब देता है: अपने संगीत को छुए बिना शोर वाले ऐप की आवाज़ कम करें, एक क्लिक में AirPods, स्पीकर और मॉनिटर के बीच बदलें, और कॉल से पहले सही माइक्रोफ़ोन चुनें। यह सब मेनू बार के एक छोटे नेटिव पैनल से, सिस्टम सेटिंग्ज़ खोले बिना।

## सुविधाएँ

### 🔊 वॉल्यूम

- मौजूदा आउटपुट डिवाइस का **सिस्टम वॉल्यूम**, सीधे मेनू बार में।
- जब macOS वॉल्यूम नियंत्रण नहीं देता, तब DDC/CI के ज़रिए **बाहरी डिस्प्ले के स्पीकर**, असामान्य रेंज बताने वाले मॉनिटर के लिए सुधारों के साथ।
- **असली शून्य**: स्लाइडर 0% पर लाने से डिवाइस पूरी तरह शांत हो जाता है, कोई हल्की आवाज़ नहीं बचती।

### 🎧 डिवाइस

- स्पीकर, हेडफ़ोन, AirPods, डिस्प्ले और अन्य डिवाइस के बीच **आउटपुट बदलें**।
- **नाम से AirPlay रिसीवर**: हर HomePod या AirPlay स्पीकर की अपनी पंक्ति होती है, और आप किसी सक्रिय समूह से एक रिसीवर पर जा सकते हैं।
- AirPods, Beats, HomePod, Apple TV, बाहरी डिस्प्ले और आपके Mac के अपने स्पीकर के लिए **पहचानने योग्य आइकन**, साथ ही वह आइकन जो डिवाइस ख़ुद देता है।
- उसी पैनल से **माइक्रोफ़ोन बदलें** और इनपुट वॉल्यूम समायोजित करें।
- **Pro नियंत्रण**: Bluetooth बैटरी स्तर देखें और लिसनिंग मोड व स्पैशियल ऑडियो बदलें।
- **पिन और छिपाएँ**: पैनल में पसंदीदा इनपुट या आउटपुट डिवाइस पिन करें या अनचाहे डिवाइस छिपाएँ।

### 🎚️ हर ऐप की मिक्सिंग

- चलते समय **किसी भी ऐप की आवाज़ कम करें**, या उसे **200%** तक बढ़ाएँ (वैकल्पिक, सेटिंग्ज़ में)।
- **आपके स्तर याद रखता है** और ऐप के फिर से चलने पर उन्हें लौटा देता है।
- वेब आधारित प्लेबैक के पीछे के **असली ऐप को पहचानता है**, उन iPad ऐप सहित जो WebKit से मीडिया चलाते हैं।
- **पिन, छिपाएँ और ब्लैकलिस्ट**: मिक्सर में ऐप पिन करें या छिपाएँ; छिपाए गए ऐप ब्लैकलिस्ट के साथ सिंक रहते हैं और मिक्सिंग से बाहर रहते हैं।

### 🍃 हल्का डिज़ाइन

- मेनू बार में चुपचाप चलता है, सेटिंग्ज़ के लिए वैकल्पिक विंडो के साथ।
- नेटिव SwiftUI, ऑडियो स्थानीय रूप से रियल टाइम में प्रोसेस होता है, किसी खाते की ज़रूरत नहीं।
- आधिकारिक ऐप Sparkle के ज़रिए खुद को अपडेट करता है।

## ओपन सोर्स और Distribution

**MacMix की हर सुविधा ओपन सोर्स है, MacMix Studio भी।** इस रिपॉज़िटरी को खुद बिल्ड करें और आपको सभी सुविधाओं के साथ पूरा ऐप मिलेगा: न लाइसेंस, न अकाउंट, कुछ भी छिपा नहीं।

Releases पेज से मिलने वाला डाउनलोड **Distribution** है: उसी ऐप का आधिकारिक बिल्ड। यह मुफ़्त है, और **MacMix Studio** एक वैकल्पिक, एक बार की ख़रीद है (14 दिन के मुफ़्त ट्रायल के साथ) जो उस बिल्ड में Studio सुविधाएँ अनलॉक करती है। कोई अलग “Studio ऐप” नहीं है; लाइसेंस उसी ऐप में सुविधाएँ अनलॉक करता है, और आपकी सेटिंग्स जैसी हैं वैसी रहती हैं।

| शामिल सुविधाएँ | <div align="center">सोर्स से बिल्ड<br><sub>(यह रिपॉज़िटरी)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> | <div align="center">Distribution<br><sub>(मुफ़्त)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> | <div align="center">Distribution<br><sub>(Studio)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> |
| --- | :---: | :---: | :---: |
| सिस्टम, डिस्प्ले और हर ऐप का वॉल्यूम | ✅ | ✅ | ✅ |
| आउटपुट, AirPlay और इनपुट डिवाइस बदलना | ✅ | ✅ | ✅ |
| हर ऐप के लिए 200% बूस्ट | ✅ | ✅ | ✅ |
| गुमनाम डायग्नोस्टिक लॉग के साथ फ़ीडबैक | ✅ | ✅ | ✅ |
| **Pro नियंत्रण** — Bluetooth डिवाइस का बैटरी स्तर, श्रवण मोड और स्पेशियल ऑडियो | ✅ | ✅ | ✅ |
| **ब्लैकलिस्ट** — चुने हुए ऐप को मिक्सिंग से बाहर रखें | ✅ | ✅ | ✅ |
| **पिन और छिपाएँ** — पैनल में डिवाइस और ऐप को पिन या छिपाएँ | ✅ | ✅ | ✅ |
| **कस्टम EQ** — हर ऐप की आवाज़ ट्यून करें और प्रीसेट सहेजें | ✅ | — | ✅ |
| **एकाधिक डिवाइस आउटपुट** — एक ऐप एक साथ कई डिवाइस पर, हर डिवाइस का अपना वॉल्यूम | ✅ | — | ✅ |
| **ऑडियो फ़ोकस** — माइक्रोफ़ोन उपयोग होने या चुने हुए ऐप के ध्वनि चलाने पर अन्य ऐप का वॉल्यूम अपने आप कम करें | ✅ | — | ✅ |
| **अभी चल रहा है** — मेनू बार और लॉक स्क्रीन पर चल रहे मीडिया को देखें और नियंत्रित करें | ✅ | — | ✅ |
| **दृश्य प्रीसेट** — डिवाइस और ऐप वॉल्यूम सहेजें, एक क्लिक में बदलें | ✅ | — | ✅ |
| **सिस्टम वॉल्यूम नियंत्रण** — आसान नियंत्रण के लिए वॉल्यूम कुंजियाँ संभालें, साथ ही मिक्स और दृश्य शॉर्टकट | ✅ | — | ✅ |
| **इनपुट डिवाइस लॉक करें** — macOS को माइक्रोफ़ोन बदलने से रोकें | ✅ | — | ✅ |
| **वैयक्तिकरण** — कस्टम थीम रंग, मेनू बार आइकन स्टाइल और डायनामिक स्विचिंग | ✅ | — | ✅ |
| डेवलपर द्वारा साइन और नोटराइज़ किया गया | — | ✅ | ✅ |
| स्वचालित अपडेट | — | ✅ | ✅ |
| **Beta का अर्ली एक्सेस** — नई सुविधाएँ सबसे पहले आज़माएँ | — | ✅ | ✅ |

> [!NOTE]
> सिर्फ़ वे हिस्से निजी रखे गए हैं जो केवल Distribution के लिए हैं: लाइसेंस सक्रियण, ख़रीद प्रक्रिया, शुरुआती परिचय और अपडेटर। MacMix को बिल्ड करने या चलाने के लिए इनमें से किसी की ज़रूरत नहीं है, और इस रिपॉज़िटरी से बने बिल्ड में इनमें से कोई शामिल नहीं होता।

## इंस्टॉल करें

1. नवीनतम रिलीज़ से [`MacMix.dmg`](https://github.com/ljmng7/MacMix/releases/latest/download/MacMix.dmg) डाउनलोड करें।
2. डिस्क इमेज खोलें और **MacMix** को **ऐप्लिकेशन** फ़ोल्डर में खींचें।
3. MacMix खोलें और मेनू बार में उसके आइकन पर क्लिक करें।

**ज़रूरतें:** macOS Sonoma 14.4 या बाद का संस्करण। हर ऐप की मिक्सिंग पहली बार इस्तेमाल करने पर **सिस्टम ऑडियो रिकॉर्डिंग** की अनुमति माँगती है; बाक़ी सब इसके बिना काम करता है।

## गोपनीयता

MacMix ऑडियो को **आपके Mac पर ही** प्रोसेस करता है। यह कभी ऑडियो रिकॉर्ड, सहेजता या अपलोड नहीं करता।

हर ऐप की मिक्सिंग macOS के ऑडियो प्रोसेस टैप पर आधारित है, इसलिए MacMix किसी दूसरे ऐप का वॉल्यूम बदले उससे पहले macOS सिस्टम ऑडियो रिकॉर्डिंग की अनुमति माँगता है। MacMix इस अनुमति का उपयोग केवल स्थानीय रियल टाइम मिक्सिंग के लिए करता है।

## सोर्स से बिल्ड करें

सोर्स से बिल्ड करने के लिए Xcode 26 या उससे नया चाहिए; Xcode 27 की सलाह दी जाती है। Xcode 16 और उससे पुराने संस्करण MacMix को बिल्ड नहीं कर सकते।

```sh
git clone https://github.com/ljmng7/MacMix.git
cd MacMix
open MacMix.xcodeproj
```

**MacMix** स्कीम चुनें और **Run** दबाएँ। Xcode Swift पैकेज (MenuBarExtraAccess और Swift Atomics) अपने आप ले आता है। आपके बिल्ड में सभी Studio सुविधाएँ अनलॉक रहती हैं।

डेवलपमेंट टीम सेट न होने पर Xcode ऐप को केवल लोकल रूप से चलाने के लिए साइन करता है, और हर नए बिल्ड के बाद macOS फिर से **सिस्टम ऑडियो रिकॉर्डिंग** अनुमति माँग सकता है। अनुमति बनाए रखने के लिए `Config/Local.example.xcconfig` को `Config/Local.xcconfig` में कॉपी करें और अपनी `DEVELOPMENT_TEAM` भरें। Git इस फ़ाइल को अनदेखा करता है।

सोर्स से बने बिल्ड खुद अपडेट नहीं होते। अपडेट करने के लिए नवीनतम सोर्स लें और फिर से बिल्ड करें।

रिग्रेशन टेस्ट साधारण स्क्रिप्ट हैं, जिन्हें केवल Xcode कमांड लाइन टूल चाहिए:

```sh
for test in tests/run-*.sh; do bash "$test"; done
```

<details>
<summary><strong>टिप्पणियाँ और सीमाएँ</strong></summary>

<br>

- ऐप मिक्सर में तभी दिखते हैं जब macOS बताता है कि वे ऑडियो चला रहे हैं।
- हर ऐप के स्तर स्थानीय रूप से सहेजे जाते हैं और वही ऐप फिर चलने पर लौटाए जाते हैं।
- डिस्प्ले वॉल्यूम के लिए ऐसा मॉनिटर चाहिए जो मौजूदा केबल या डॉक पर DDC/CI स्पीकर वॉल्यूम (VCP `0x62`) सपोर्ट करे। DisplayLink एडैप्टर, कुछ HDMI कनेक्शन, टीवी और ऑन-स्क्रीन मेनू में DDC/CI बंद वाले डिस्प्ले में यह उपलब्ध न हो सकता है।
- AirPlay रिसीवर के नाम AirPlay डिवाइस के डेटा स्रोतों से आते हैं। अगर macOS नाम नहीं बताता, तो MacMix अनुमान लगाने के बजाय सामान्य AirPlay डिवाइस दिखाता है।

</details>

## MacMix का समर्थन करें

सोर्स से बिल्ड करना मुफ़्त है और मुफ़्त ही रहेगा। अगर MacMix आपके दिन का हिस्सा बन गया है, तो **MacMix Studio** ख़रीदने पर विचार करें: एक बार की ख़रीद जो Distribution — साइन किया हुआ, नोटराइज़्ड और खुद अपडेट होने वाला आधिकारिक ऐप — में Studio सुविधाएँ अनलॉक करती है और MacMix के विकास को सीधे सहयोग देती है।

<p align="center">
  <a href="https://macmix.jazminli.com/studio"><img src="https://img.shields.io/badge/%E0%A4%AA%E0%A4%BE%E0%A4%8F%E0%A4%81-MacMix_Studio-7A5CFA?style=for-the-badge&labelColor=241A3D" alt="MacMix Studio पाएँ"></a>
</p>

बग रिपोर्ट और सुझाव [Issues](https://github.com/ljmng7/MacMix/issues) में स्वागत योग्य हैं। कोड में योगदान देने के लिए [योगदान गाइड](../../CONTRIBUTING.md) देखें; पुल रिक्वेस्ट के लिए हस्ताक्षरित कॉन्ट्रिब्यूटर लाइसेंस एग्रीमेंट (CLA) ज़रूरी है।

## लाइसेंस और ट्रेडमार्क

MacMix फ़्री सॉफ़्टवेयर है: आप इसे [GNU जनरल पब्लिक लाइसेंस, संस्करण 3](../../LICENSE) (GPL-3.0) की शर्तों के तहत फिर से वितरित और/या संशोधित कर सकते हैं। 2.3.2 तक के संस्करण MIT लाइसेंस के तहत जारी किए गए थे; उन शर्तों पर मिला कोड उन्हीं शर्तों पर उपलब्ध रहता है।

**ट्रेडमार्क।** “MacMix” नाम और MacMix ऐप आइकन आधिकारिक ऐप की पहचान हैं और केवल आधिकारिक बिल्ड के लिए आरक्षित हैं। GPL कोड पर लागू होता है, नाम या ब्रांड पर नहीं। अगर आप कोई फ़ोर्क या संशोधित बिल्ड वितरित करते हैं, तो उसे अलग नाम, अलग आइकन और अलग बंडल आइडेंटिफ़ायर दें, और उसे आधिकारिक MacMix के रूप में पेश न करें। अपने लिए MacMix बिल्ड करना और चलाना हमेशा ठीक है।

ऐप आइकन, स्क्रीनशॉट और अन्य ब्रांड सामग्री GPL के दायरे में **नहीं** हैं और बिना अनुमति के दोबारा इस्तेमाल नहीं की जा सकतीं — देखें [ब्रांड सामग्री](../../BRAND-ASSETS.md)।
