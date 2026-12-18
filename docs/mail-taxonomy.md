# Mail classification taxonomy

Taxonomy v3 for Gemini Decision 2 (`gemini-decision-2`) through the Decisions API. Each email is one request with one `noul` (yes/no) question per category plus three `noul` flags:

- `cat_<tag>` — independent yes/no questions, one per category, built from the template below. Multiple categories can apply to the same email when their probabilities clear the threshold.
- `action` — recipient must reply, submit, register, pay, confirm or accept.
- `deadline` — concrete deadline, expiry or limited-time window for an action.
- `urgent` — emergency or immediately time-critical matter (including blood/health emergencies).

Unmatched mail (no category reaches the threshold) stays untagged in the triage queue; there is no catch-all `other` question. Thresholds in the config are `category_probability` = 0.85 and `flag_probability` = 0.7. `related_groups` adds a combined-score rule for related categories: when the group's probabilities sum to at least `sum_threshold`, the highest-probability member is tagged, plus the second-highest if its probability is at least `member_floor` (at most `max_members`, 2). The groups are: personal `newsletters` (`news`, `aireads`, `devreads`; sum 0.85, floor 0.15), `finance` (`bank`, `invest`, `orders`, `subscriptions`; sum 0.85, floor 0.25), `accounts_services` (`accounts`, `security`, `devtools`, `socials`; sum 0.85, floor 0.25), `travel_trips` (`trips`, `travel`, `orders`; sum 0.85, floor 0.25), and IISER `campus_life` (`clubs`, `fest`, `council`, `sports`; sum 0.85, floor 0.15). This avoids lowering the global threshold and adding unrelated multi-label noise. Decision-policy changes only (thresholds/related groups) can be applied to the existing ledger with `mail-classify --recompute-tags` without re-calling the API; prompt/taxonomy changes still need a version bump before reclassifying. Question keys stay lowercase ASCII (`[A-Za-z0-9_-]+`) and within the 1–1000 questions limit. None of the tags collide with Gmail's own labels that Lieer syncs (`inbox`, `unread`, `sent`, `important`, `attachment`, `personal`, `updates`, `social`, `promotions`, `forums`, and similar). Keep the same question batch shape in production because changing sibling questions can shift Decision 2 probabilities slightly.

## IISER (`ms22174@iisermohali.ac.in`) — 29 categories

| Tag            | Criteria description                                                                                                                                                                         |
| -------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `career`       | Jobs, internships, placements, recruiting, placement-cell opportunities or inquiries, and career-guidance workshops or industry career events.                                               |
| `scholarships` | Scholarships, fellowships, financial aid and tuition waivers (DAAD, Shreyas, BSERC and similar).                                                                                             |
| `finance`      | Institute fees, invoices, payments, reimbursements, insurance and finance-office correspondence such as Flywire or fee receipts.                                                             |
| `exams`        | Exams, midsem and endsem schedules, datesheets, evaluation, grades, results and transcripts.                                                                                                 |
| `courses`      | Coursework: NPTEL, enrollment, assignments, lecture notes, course schedules and course material.                                                                                             |
| `tsukuba`      | All University of Tsukuba and RESCEU exchange-program correspondence, including required trainings, visas, registration, courses, Shikano, and administrative notices from exchange offices. |
| `council`      | Student council and institute governance: senate, open house, general body meetings and student representatives.                                                                             |
| `rooms`        | Hostel rooms: allotment, swaps, partition, shifting, wardens and accommodation matters.                                                                                                      |
| `mess`         | Mess committee, mess menus, canteen, food outlets, meal plans and dining services.                                                                                                           |
| `facilities`   | Campus facilities and utilities: water tanks, lifts, salon, washing machines, cleaning, electricity, internet, WiFi and maintenance.                                                         |
| `wellbeing`    | Health and wellbeing: counselling, medical care, mental health, wellness camps and related support.                                                                                          |
| `notices`      | Official institute circulars and general administrative announcements that do not fit a more specific category (holidays, institute events, official requests, condolences).                 |
| `fest`         | Festivals and cultural celebrations: Diwali, Holi, Eid, Christmas, Navratri, Lohri, foundation-day celebrations and festive events.                                                          |
| `clubs`        | Student clubs and their activities: science, astronomy, drama, music, movies, gaming, quiz, dance and other club announcements.                                                              |
| `seminars`     | Academic and research talks, colloquia, seminars, conferences, workshops and lectures (not career-guidance sessions, club activities or social events).                                      |
| `library`      | Library and e-library services: librarian mail, book loans, databases, MyLOFT and electronic resources.                                                                                      |
| `accounts`     | Account and login correspondence: OTPs, verification codes, password resets, registration, activation and service or campus-IT account notifications.                                        |
| `thesis`       | Thesis, dissertation and synopsis matters, including direct supervisor correspondence about the thesis.                                                                                      |
| `lostfound`    | Lost and found, missing items, theft, complaints, RTI, safety notices and CCTV requests.                                                                                                     |
| `faith`        | Religious events and observances: havan, puja, aarti, mandir, Chhath and similar.                                                                                                            |
| `debate`       | Open letters, statements, demands, condemnations, and discrimination or campus-safety debates and collective responses.                                                                      |
| `peers`        | Mail from fellow students or shared notes, books and study material from peers.                                                                                                              |
| `faculty`      | Direct academic or personal correspondence with IISER faculty or staff that does not fit a specific category such as exams, courses, seminars, research or thesis.                           |
| `dev`          | Developer and open-source list notifications and code-hosting activity such as GitHub issues, pull requests, invitations, Discourse and FlutterFlow.                                         |
| `research`     | Academic publishing and research collaboration: journals, publishers, peer review invitations, manuscripts, preprints and coauthor correspondence.                                           |
| `shares`       | Shared-document notifications: Google Drive, Docs, Sheets or Slides invitations, comments, access requests and file shares.                                                                  |
| `forms`        | Surveys, feedback forms, registration forms and data-collection requests.                                                                                                                    |
| `bounces`      | Mail delivery failures and bounces: Mailer-Daemon, postmaster, undeliverable or delayed-delivery notifications.                                                                              |
| `sports`       | Sports, games, gym and fitness events, tournaments and recreation.                                                                                                                           |

## Personal (`kshitishkumarratha@gmail.com`) — 24 categories

| Tag             | Criteria description                                                                                                                                                                                               |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `security`      | Account and payment security: OTPs, verification codes, password resets, login and security alerts, suspicious activity, KYC and breach notifications (not routine account-verification-complete notices).         |
| `bank`          | Bank and card activity: statements, transaction alerts, repayments, balances, UPI and credit-card mail.                                                                                                            |
| `trips`         | Confirmed travel: bookings, tickets, PNRs, itineraries, boarding passes, reservations, visas and check-ins.                                                                                                        |
| `travel`        | Travel promotions and marketing from airlines, booking sites and travel services.                                                                                                                                  |
| `aireads`       | AI newsletters, AI blogs and AI community mail.                                                                                                                                                                    |
| `learn`         | Learning apps and courses: Duolingo, Khan Academy, chess and language platforms, and study services.                                                                                                               |
| `compete`       | Competitions and challenges: Kaggle, hackathons, Hacktoberfest, Marimo and contest announcements.                                                                                                                  |
| `devreads`      | Developer newsletters and reading lists such as dev.to.                                                                                                                                                            |
| `news`          | General news and newsletters that are not specifically about AI or development.                                                                                                                                    |
| `jobs`          | Job boards, recruiting and employment opportunities.                                                                                                                                                               |
| `orders`        | Purchase and order updates: order confirmations, shipping, delivery and purchase receipts with payment details.                                                                                                    |
| `shopping`      | Shopping and marketing promotions from retail and service sites.                                                                                                                                                   |
| `socials`       | Social-media notifications and updates from Instagram, X, Reddit, Pinterest, LinkedIn and Snapchat.                                                                                                                |
| `invest`        | Investments and credit: brokerage, mutual funds, crypto, credit score and credit reports.                                                                                                                          |
| `intl`          | Japan and international services: Tsukuba and UTokyo mail, GTN, Rakuten, MoneyForward, Japanese banks and remittance services.                                                                                     |
| `devtools`      | Developer tools and AI product updates, promotions and notifications (not billing or account-administration notices, login or security mail, or code-hosting activity).                                            |
| `accounts`      | Routine service-account notices from platforms such as Google, YouTube, OpenAI, Fiverr and Zulip: verification-complete notices, policy changes, feature updates and account administration (not security alerts). |
| `admissions`    | University admissions and applications: application portals, admission decisions, recommendation letters and application documents.                                                                                |
| `subscriptions` | Subscription and membership lifecycle: renewals, trial expiry, plan or price changes and cancellation notices (not individual purchase receipts).                                                                  |
| `devactivity`   | Code-hosting activity: GitHub, GitLab or Codeberg issues, pull requests, reviews, mentions, repository invitations and collaborator notifications.                                                                 |
| `greetings`     | Personal greetings and correspondence: birthday or anniversary wishes and personal notes from people or brands.                                                                                                    |
| `docs`          | Official personal documents: identity, education, insurance, tax, legal, contracts and certificates, excluding bank statements and purchase receipts.                                                              |
| `health`        | Medical and health services: appointments, prescriptions, lab reports, clinics and health-related notices.                                                                                                         |
| `govt`          | Government and civic services: passport, visa, Aadhaar, taxes, EPFO and official government correspondence (not login, OTP or other credential notices).                                                           |

## Category question template

Each category `<tag>` becomes its own `noul` question with key `cat_<tag>` and instructions:

> Does this email fit the \{tag} category? \{description}

## Flag questions (both accounts)

| Tag        | Instructions                                                                                                                                                   | `true_description`                                                                                                                                                   | `false_description`                                                                                                                 |
| ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `action`   | Does this email require the recipient to take an action: reply, submit or fill a form, register, RSVP, pay, upload, confirm, or accept an invitation or share? | The email asks the recipient to do something: reply, submit or complete a form, register, RSVP, pay, upload, confirm, accept an invitation or take a similar action. | Informational, notification, newsletter or promotional mail with nothing for the recipient to do.                                   |
| `deadline` | Does this email give a concrete deadline, expiry date or limited-time window by which the recipient must act?                                                  | The email states a specific deadline, expiry date, submission date or limited-time window for an action.                                                             | No concrete deadline or expiry date is given for the recipient; event dates, publication dates and open-ended notices do not count. |
| `urgent`   | Is this email urgent or an emergency requiring immediate attention?                                                                                            | An emergency, safety or security incident, urgent request or immediately time-critical matter, including blood-donation or health emergencies.                       | Routine, scheduled or non-urgent mail, even if it contains a deadline or asks for an action.                                        |

## Token and cost impact

Using `cl100k_base` as a tokenizer proxy, one request's question payload is about 1,694 tokens for IISER (32 questions) and 1,390 for personal (27 questions). Across the corpus that is ~35.4M + ~11.9M = ~47.3M question tokens. Adding full content (~31.5M tokens) and request framing (~2M) gives ~81M tokens total, about $8.1 one-time at $0.10/M for Decision 2. The Cloud Decisions API in preview has no free tier and bills the same \$0.10/M input tokens to the linked Google Cloud project; the project is `email-classification-515815` and the ₹1,000 billing balance covers the one-time run. Requests are billed as input tokens only; output is 0 tokens. The client smooths requests (defaults: 12 workers, 260 RPM, 800k TPM) and pauses all workers globally on 429/capacity contention, retrying for up to `--capacity-timeout` seconds (default 1800) before exiting, so wall time depends on shared preview capacity.

## Label migration notes

- Gmail labels already exist for all old tag names; `urgent` remains in use on IISER as a flag.
- New labels to create: IISER `research`, `shares`, `forms`, `bounces`, `sports`, `action`, `deadline`; personal `admissions`, `subscriptions`, `devactivity`, `greetings`, `docs`, `health`, `govt`, `action`, `deadline`, `urgent`.
- All flags sync to Gmail as normal labels; the classifier does not use a marker tag because the JSONL ledger under `~/.local/state/lieer/classify/` tracks processed Gmail IDs.
- Multi-label emails get all categories whose probability clears `category_probability`, plus each flag whose probability clears `flag_probability`, as separate Gmail labels.

## Tooling and runbook

The machine-readable spec is `modules/tui/mail-taxonomy.json`. Two commands are installed by the Home Manager config:

- `mail-classify` — `gemini-decision-2` Decisions API client. Defaults to the Google Cloud backend (`aiplatform.googleapis.com/v1beta1/projects/email-classification-515815/locations/global/decisions`, IAM/ADC auth, no API key; user credentials send `X-Goog-User-Project`). `--backend ai-studio` with `--api-key-file`/`GEMINI_API_KEY` remains available as a fallback. Writes resumable results to `~/.local/state/lieer/classify/<account>.jsonl`; `--limit N` tests a subset, `--gids ...` classifies selected Gmail IDs, `--dry-run` shows pending counts, `--validate-config` checks the taxonomy limits, `--recompute-tags` recomputes ledger tags from stored probabilities after a threshold/related-group change (no API calls), `--apply-tags` applies tags to notmuch for incremental sync (no marker tag), `--adc-file` points at a service-account JSON key or ADC file.
- `mail-relabel` — reads the JSONL ledger and applies it to Gmail in bulk: creates missing user labels, clears taxonomy labels from every local message (in case of blocks, wait or stop timers), adds desired labels per tag, then runs `gmi pull` and compares notmuch tag counts against the ledger. `--dry-run` shows planned calls/labels without changing Gmail; `--limit N` modifies a subset for testing.

One-time migration sequence:

1. In the Google Cloud project `email-classification-515815`, enable the Vertex AI / Gemini platform API (`aiplatform.googleapis.com`) and confirm billing is linked. The caller needs `roles/aiplatform.user`; user ADC credentials also need `roles/serviceusage.serviceUsageConsumer` for the `X-Goog-User-Project` quota header (project owners have both; for a service account grant `roles/aiplatform.user` and omit the quota header, which the script does automatically).
1. Authenticate with Application Default Credentials, either:
   - user ADC (browser login): `nix shell nixpkgs#google-cloud-sdk -c bash -c 'gcloud auth application-default login && gcloud auth application-default set-quota-project email-classification-515815'`, or
   - a service-account JSON key downloaded from Cloud Console (IAM & Admin → Service Accounts → Keys), stored privately and passed via `--adc-file` or `GOOGLE_APPLICATION_CREDENTIALS`.
1. `rebuild` to install `mail-classify` and `mail-relabel`.
1. Stop the mail timers while the bulk migration runs: `systemctl --user stop lieer-iiser.timer lieer-personal.timer email-classify-backfill.timer` (or `email-toggle off`). `mail-relabel` also refuses to run if a sync holds the account lock.
1. Run `mail-classify --account all` (resumable; use `--gids` or `--limit N` for a small verification batch first). Check token totals and output JSONL.
1. Run `mail-relabel --account all --dry-run`, then `mail-relabel --account all`. The tool holds the account lock, applies Gmail labels, pulls, and reports verification mismatches (pre-existing unindexed local files or duplicate Message-IDs can cause small diffs).
1. Done in the repo: the Lieer sync scripts and `classify-backfill` now call `mail-classify --account <account> --apply-tags --quiet` instead of the old `rule-mail`; aerc's query map is derived from `mail-taxonomy.json`. Restart timers with `email-toggle on` after `rebuild`. Do not delete stray Gmail labels on personal (`tsukuba`, `peers`, `finance`) automatically; `social` is a Gmail category tag and must not be written as a classifier tag.
