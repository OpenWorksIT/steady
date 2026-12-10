// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Shown once on first launch, before sign-in. DRAFT for the practice to approve.
// Change [privacyNoticeVersion] whenever the text changes so everyone sees it again.
const privacyNoticeVersion = 'privacy-6';

const privacyNoticeTitle = 'Your privacy';

const privacyNoticeSections = <(String, String)>[
  (
    'What Steady is',
    'Steady connects you with your clinician between sessions. You can record how you are feeling, '
        'complete questionnaires and exercises your clinician sends you, and, if you choose, share a daily '
        'summary of your watch data.',
  ),
  (
    'What is collected',
    'Your name and email address; your check-ins and anything you write in them; your answers to questionnaires '
        'and exercises; and, only if you turn it on, daily summaries of heart rate, sleep, steps and blood oxygen '
        'from your watch. Medication reminders your clinician sets (the medicine, dose and instructions as they write them) '
        'and, if they ask you to, whether you took it each time. Your ID or passport number, which your clinician adds: every file exported about you opens '
        'only with it, and if your practice is in Steady\'s network, a clinician at another practice can find you by it '
        'to ask whether they may see your Steady (nothing is shown until you say yes). Also some technical details: '
        'the app version and kind of phone, your time zone, a notification token so the app can tell you when something '
        'new arrives, and the internet address you connect from, which the practice keeps in its access log for security.',
  ),
  (
    'Who can see it',
    'Your own clinician. Another clinician at the practice only if your clinician shares your record with '
        'them (for supervision or cover); you can see who in Settings. The practice\'s master clinician and '
        'administrator see your name and whether your app is set up and connected, not what you share. Your '
        'clinician may add what you share to your clinical record at the practice; if the practice uses an AI '
        'note-taking service, its consent statement says so. When you join you choose whether the practice may contact '
        'you about what you share in Steady; you can change that in Settings. OpenWorks IT runs the practice\'s server on its behalf: '
        'it can technically reach the server to keep it running, does not read patients\' information, and is bound to '
        'keep it confidential. A clinician at another practice sees your Steady only if you say yes in the app, for '
        'that clinician; they can save a copy in your record at their practice, and you can stop it at any time in '
        'Settings. If your care moves to another practice, your Steady can move there too, only if you and your practice '
        'both agree. Your information is not sold, not used for advertising, and not shared with anyone else unless you '
        'say yes, as above, or the law requires it.',
  ),
  (
    'How it is protected',
    'Information travels over encrypted connections and is stored on the practice\'s own servers in South Africa. '
        'Your clinician can only see their own patients, and who opens your record, and when, is logged. Practice '
        'staff sign in with a password, a code and a device they have linked. Notifications reach Android phones '
        'through Google\'s Firebase Cloud Messaging and iPhones through Apple, and only ever say "New notification": '
        'never your name, scores or what you wrote. Emails to you are only about your account (such as a deletion you '
        'asked for) and never contain what you shared.',
  ),
  (
    'Your rights under POPIA',
    'Your information is handled under the Protection of Personal Information Act. You may ask to see it, to '
        'correct it, or to have it deleted (subject to the practice\'s duty to keep clinical records), and you may '
        'stop using the app or stop sharing watch data at any time. You may also complain to the Information '
        'Regulator of South Africa. Ask your clinician for the practice\'s Information Officer details.',
  ),
  (
    'Not an emergency service',
    'Nobody watches Steady around the clock. If you need help urgently, use the crisis numbers shown in the app.',
  ),
];
