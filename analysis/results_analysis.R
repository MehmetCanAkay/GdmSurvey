# =============================================================================
# GDM LLM Çalışması - İstatistik Analiz Scripti
#
# Donmuş SQLite kopyasını (data/study_final.db) okur. Proje kök dizininden:
#   Rscript analysis/results_analysis.R
# Çıktılar analysis/output/ altına yazılır (sonuclar.txt ve sonuclar.xlsx).
#
# Final analizden önce yazılan kurallar (19 Aralık 2026). Model bazında ön inceleme
# bu kurallardan önce yapıldığı için plan önceden kayıtlı (pre-registered) sayılmaz.
# - Birincil analiz üç hekimin (E1-E3) puanlarıyla yapılır. Üçü de 240 yanıtın
#   hepsini puanladığı için tasarım dengelidir. Diyetisyen (E4) yalnızca mutfak ve
#   oruç eksenlerini puanladığından ayrı ve duyarlılık analizinde raporlanır.
# - Güvenlik sorunu, birincil: üç hekimden en az ikisi işaretlediyse var.
#   Duyarlılık: üç hekimden en az biri işaretlediyse var.
# - Modeller arası fark: her soru bir blok (n = 30); değer, o soru-model ikilisinde
#   iki tekrar ve üç hekimin ortalamasıdır. Friedman, ardından Conover post-hoc
#   ve Holm düzeltmesi. Etki büyüklüğü Kendall W.
# - GQS sıralı ölçek olduğundan düzeltilmiş model, sıralı karma modeldir (clmm):
#   soru, soru x model ve yanıt rastgele; model ve uzman sabit etki.
# - Uzmanlar arası uyum: ICC, iki yönlü, mutlak uyum; tek uzman ve ortalama.
#   Güvenlik (evet/hayır) için gözlenen uyum, Fleiss kappa ve Gwet AC1.
# - Test-tekrar test: her modelde 1. ve 2. tekrarın hekim ortalaması, ICC(1,1).
# - CAS için Cronbach alfa hesaplanmaz: maddeler soruya göre farklı alt kümelerde
#   puanlanır ve bazı madde çiftleri (ör. Türkiye sağlık sistemi) hiçbir soruda
#   birlikte puanlanmaz; madde korelasyonu tanımsız kalır. CAS yüzde olarak raporlanır.
# =============================================================================

required_packages <- c(
  "DBI", "RSQLite",    # Veritabanı bağlantısı
  "dplyr", "tidyr",    # Veri düzenleme
  "irr",               # ICC ve Fleiss kappa
  "ordinal",          # Sıralı karma model (clmm)
  "PMCMRplus",         # Friedman sonrası Conover testi
  "writexl",           # Excel çıktı
  "ggplot2"            # Makale şekilleri
)

for (pkg in required_packages) {
  if (!requireNamespace(pkg, quietly = TRUE)) {
    install.packages(pkg, repos = "https://cran.r-project.org")
  }
  suppressPackageStartupMessages(library(pkg, character.only = TRUE))
}

PHYSICIANS <- c("E1", "E2", "E3")
ALL_RATERS <- c(PHYSICIANS, "E4")
SCORE_METRICS <- c("gqs", "discern_total", "cas_pct", "checklist_pct", "checklist_weighted_pct")
READABILITY_METRICS <- c("atesman_score", "bezirci_yilmaz_grade", "word_count", "sentence_count")

output_dir <- "analysis/output"
dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)
sink(file.path(output_dir, "sonuclar.txt"), split = TRUE)

fmt_p <- function(p) ifelse(p < 0.001, "<0.001", sprintf("%.3f", p))

show <- function(title, df) {
  cat("\n", title, "\n", sep = "")
  print(as.data.frame(df), row.names = FALSE)
}

# =============================================================================
# 1. VERİ
# =============================================================================

db_path <- Sys.getenv("GDM_ANALYSIS_DB", "data/study_final.db")
if (!file.exists(db_path)) {
  stop("Donmuş veritabanı bulunamadı: ", db_path, ". Proje kök dizininden çalıştırın.")
}
con <- dbConnect(RSQLite::SQLite(), db_path)
scores_all <- dbGetQuery(con, "
  SELECT s.*, r.question_id, r.model_id, r.repetition,
         q.axis, q.type AS question_type, m.provider
  FROM scores s
  JOIN responses r USING (response_id)
  JOIN questions q USING (question_id)
  JOIN models m USING (model_id)
")
readability_df <- dbGetQuery(con, "
  SELECT rd.*, r.question_id, r.model_id, q.axis, q.type AS question_type, m.provider
  FROM readability rd
  JOIN responses r USING (response_id)
  JOIN questions q USING (question_id)
  JOIN models m USING (model_id)
")
dbDisconnect(con)

if (nrow(scores_all) == 0) stop("Veritabanında puan yok: ", db_path)

scores_all$model <- paste(scores_all$model_id, scores_all$provider)
readability_df$model <- paste(readability_df$model_id, readability_df$provider)
phys <- scores_all %>% filter(evaluator_id %in% PHYSICIANS)

cat(sprintf("Veri: %s\n  %d yanıt, %d puan (hekim %d, diyetisyen %d)\n",
            db_path, n_distinct(scores_all$response_id), nrow(scores_all),
            nrow(phys), sum(scores_all$evaluator_id == "E4")))

# =============================================================================
# 2. TANIMLAYICI İSTATİSTİKLER (hekimler)
# =============================================================================

describe_by <- function(df, groups, metrics) {
  df %>%
    pivot_longer(all_of(metrics), names_to = "olcum", values_to = "deger") %>%
    filter(!is.na(deger)) %>%
    group_by(across(all_of(c("olcum", groups)))) %>%
    summarise(n = n(), ort = mean(deger), ss = sd(deger), medyan = median(deger),
              q1 = quantile(deger, 0.25), q3 = quantile(deger, 0.75), .groups = "drop") %>%
    mutate(across(where(is.double), ~ round(.x, 2)))
}

desc_model <- describe_by(phys, "model", SCORE_METRICS)
desc_axis <- describe_by(phys, c("axis", "model"), SCORE_METRICS)
desc_type <- describe_by(phys, c("question_type", "model"), SCORE_METRICS)
desc_readability <- describe_by(readability_df, "model", READABILITY_METRICS)
show("=== Model bazında puanlar (hekimler) ===", desc_model)
show("=== Model bazında okunabilirlik ===", desc_readability)

# =============================================================================
# 3. MODELLER ARASI FARK: FRIEDMAN + CONOVER (HOLM)
# =============================================================================

friedman_by_question <- function(df, metric, label) {
  wide <- df %>%
    group_by(question_id, model) %>%
    summarise(v = mean(.data[[metric]], na.rm = TRUE), .groups = "drop") %>%
    pivot_wider(names_from = model, values_from = v)
  m <- as.matrix(wide[, sort(setdiff(names(wide), "question_id"))])
  rownames(m) <- wide$question_id  # Conover testi blokları satır adından okur
  m <- m[complete.cases(m), , drop = FALSE]
  ft <- friedman.test(m)
  ph <- frdAllPairsConoverTest(m, p.adjust.method = "holm")
  pairs <- as.data.frame(as.table(ph$p.value)) %>%
    filter(!is.na(Freq)) %>%
    transmute(olcum = label, model_1 = as.character(Var2), model_2 = as.character(Var1),
              p_holm = fmt_p(Freq))
  summary_row <- data.frame(
    olcum = label, n_soru = nrow(m), ki_kare = round(unname(ft$statistic), 2),
    sd = unname(ft$parameter), p = fmt_p(ft$p.value),
    kendall_w = round(unname(ft$statistic) / (nrow(m) * (ncol(m) - 1)), 3)
  )
  list(ozet = summary_row, ikili = pairs)
}

friedman_runs <- list(
  friedman_by_question(phys, "gqs", "GQS"),
  friedman_by_question(phys, "discern_total", "DISCERN"),
  friedman_by_question(phys, "cas_pct", "CAS (%)"),
  friedman_by_question(phys, "checklist_pct", "Kapsamlılık (%)"),
  friedman_by_question(phys, "checklist_weighted_pct", "Ağırlıklı kapsamlılık (%)"),
  friedman_by_question(readability_df, "atesman_score", "Ateşman"),
  friedman_by_question(readability_df, "bezirci_yilmaz_grade", "Bezirci-Yılmaz"),
  friedman_by_question(readability_df, "word_count", "Kelime sayısı"),
  # Duyarlılık: diyetisyen dahil tüm uzmanlar
  friedman_by_question(scores_all, "gqs", "GQS (tüm uzmanlar)")
)
friedman_summary <- bind_rows(lapply(friedman_runs, `[[`, "ozet"))
friedman_pairs <- bind_rows(lapply(friedman_runs, `[[`, "ikili"))
show("=== Friedman (blok = soru) ===", friedman_summary)
show("=== Conover ikili karşılaştırma, Holm düzeltmeli p ===", friedman_pairs)

# =============================================================================
# 4. GQS SIRALI KARMA MODEL
# =============================================================================

phys$gqs_ord <- factor(phys$gqs, levels = 1:5, ordered = TRUE)
clmm_table <- tryCatch({
  phys$soru_model <- interaction(phys$question_id, phys$model, drop = TRUE)
  fit <- clmm(gqs_ord ~ model + evaluator_id + (1 | question_id) + (1 | soru_model) + (1 | response_id),
              data = phys)
  co <- summary(fit)$coefficients
  rows <- grep("^model", rownames(co))
  data.frame(
    terim = sub("^model", "", rownames(co)[rows]),
    referans = levels(factor(phys$model))[1],
    OR = signif(exp(co[rows, 1]), 3),
    alt_95 = signif(exp(co[rows, 1] - 1.96 * co[rows, 2]), 3),
    ust_95 = signif(exp(co[rows, 1] + 1.96 * co[rows, 2]), 3),
    p = fmt_p(co[rows, 4])
  )
}, error = function(e) data.frame(hata = conditionMessage(e)))
show("=== GQS sıralı karma model (odds oranı, referansa göre) ===", clmm_table)
cat("\nOrantılı odds varsayımı, uzman etkisi (rastgele etkisiz clm, nominal test): p ",
    fmt_p(nominal_test(clm(gqs_ord ~ model + evaluator_id, data = phys))["evaluator_id", "Pr(>Chi)"]), "\n", sep = "")

# =============================================================================
# 5. UZMANLAR ARASI UYUM
# =============================================================================

rater_wide <- function(df, raters, metric) {
  df %>%
    filter(evaluator_id %in% raters) %>%
    select(response_id, evaluator_id, all_of(metric)) %>%
    pivot_wider(names_from = evaluator_id, values_from = all_of(metric)) %>%
    select(all_of(raters)) %>%
    na.omit()
}

icc_rows <- function(df, raters, metric, yanitlar) {
  wide <- rater_wide(df, raters, metric)
  bind_rows(lapply(c("single", "average"), function(unit) {
    r <- icc(wide, model = "twoway", type = "agreement", unit = unit)
    data.frame(olcum = metric, yanitlar = yanitlar, uzmanlar = paste(raters, collapse = "-"),
               n_yanit = r$subjects, birim = ifelse(unit == "single", "tek uzman", "ortalama"),
               icc = r$value, alt_95 = r$lbound, ust_95 = r$ubound)
  }))
}

# Trendyol'un çok düşük puanları ICC'yi yükselttiği için ticari modeller ayrıca hesaplanır.
commercial <- scores_all %>% filter(model_id != "M4")
trendyol <- scores_all %>% filter(model_id == "M4")
icc_table <- bind_rows(lapply(c("gqs", "discern_total", "cas_pct", "checklist_weighted_pct"), function(metric) {
  bind_rows(icc_rows(scores_all, PHYSICIANS, metric, "Tüm modeller"),
            icc_rows(scores_all, ALL_RATERS, metric, "Tüm modeller"),
            icc_rows(commercial, PHYSICIANS, metric, "Ticari modeller"))
}))
show("=== ICC (iki yönlü, mutlak uyum) ===", icc_table %>% mutate(across(where(is.double), ~ round(.x, 3))))

# İkili puanda (evet/hayır) gözlenen uyum, Fleiss kappa ve Gwet AC1
agreement <- function(m) {
  r <- ncol(m); k1 <- rowSums(m); k0 <- r - k1
  pa <- mean((k1 * (k1 - 1) + k0 * (k0 - 1)) / (r * (r - 1)))
  p1 <- mean(k1 / r); pe_f <- p1^2 + (1 - p1)^2; pe_g <- 2 * p1 * (1 - p1)
  c(gozlenen_uyum = pa, fleiss_kappa = (pa - pe_f) / (1 - pe_f), gwet_ac1 = (pa - pe_g) / (1 - pe_g))
}
set.seed(20261219)
agreement_table <- bind_rows(lapply(list(
  list("Tüm modeller", scores_all, PHYSICIANS), list("Tüm modeller", scores_all, ALL_RATERS),
  list("Ticari modeller", commercial, PHYSICIANS), list("Trendyol", trendyol, PHYSICIANS)
), function(s) {
  m <- as.matrix(rater_wide(s[[2]], s[[3]], "safety_issue"))
  ci <- apply(replicate(5000, agreement(m[sample(nrow(m), replace = TRUE), , drop = FALSE])), 1,
              quantile, c(0.025, 0.975), na.rm = TRUE)
  est <- agreement(m)
  data.frame(yanitlar = s[[1]], uzmanlar = paste(s[[3]], collapse = "-"), n_yanit = nrow(m),
             olcu = names(est), deger = est, alt_95 = ci[1, ], ust_95 = ci[2, ])
}))
show("=== Zarar uyumu (5.000 bootstrap %95 GA) ===", agreement_table %>% mutate(across(where(is.double), ~ round(.x, 3))))

# =============================================================================
# 6. GÜVENLİK SORUNU ORANLARI
# =============================================================================

safety_response <- scores_all %>%
  group_by(response_id, model) %>%
  summarise(hekim_isaret = sum(safety_issue[evaluator_id %in% PHYSICIANS]),
            .groups = "drop") %>%
  mutate(cogunluk = hekim_isaret >= 2, en_az_bir = hekim_isaret >= 1)

rate_with_ci <- function(x, n) {
  ci <- binom.test(x, n)$conf.int
  sprintf("%d/%d (%.1f%%; 95%% CI %.1f–%.1f)", x, n, 100 * x / n, 100 * ci[1], 100 * ci[2])
}
safety_table <- safety_response %>%
  group_by(model) %>%
  summarise(n = n(), cogunluk_n = sum(cogunluk), en_az_bir_n = sum(en_az_bir), .groups = "drop") %>%
  mutate(birincil_cogunluk = mapply(rate_with_ci, cogunluk_n, n),
         duyarlilik_en_az_bir = mapply(rate_with_ci, en_az_bir_n, n))
safety_by_rater <- scores_all %>%
  group_by(evaluator_id, model) %>%
  summarise(n = n(), isaretli = sum(safety_issue), yuzde = round(100 * mean(safety_issue), 1),
            .groups = "drop")
show("=== Güvenlik sorunu (yanıt başına) ===", safety_table %>% select(model, birincil_cogunluk, duyarlilik_en_az_bir))
show("=== Güvenlik işaretleme oranı, uzman x model ===", safety_by_rater)

# =============================================================================
# 7. TEST-TEKRAR TEST (1. ve 2. tekrar)
# =============================================================================

retest_table <- bind_rows(lapply(c("gqs", "checklist_weighted_pct"), function(metric) {
  phys %>%
    group_by(model, question_id, repetition) %>%
    summarise(v = mean(.data[[metric]]), .groups = "drop") %>%
    pivot_wider(names_from = repetition, values_from = v, names_prefix = "tekrar_") %>%
    group_by(model) %>%
    group_modify(~ {
      r <- icc(.x[, c("tekrar_1", "tekrar_2")], model = "oneway", unit = "single")
      data.frame(olcum = metric, n_soru = r$subjects, icc = r$value, alt_95 = r$lbound, ust_95 = r$ubound)
    }) %>%
    ungroup()
}))
show("=== Test-tekrar test, ICC(1,1) ===", retest_table %>% mutate(across(where(is.double), ~ round(.x, 3))))

# Düşük ICC'nin kaynağı: iki yanıtın kalitesi mi farklı, yoksa uzman ölçüm hatası mı?
# Her hekimin iki yanıta verdiği puanların farkı alınır; hekimin genel eğilimi ve o soruya
# özgü eğilimi farkta sadeleşir. Hekimler arası kalan değişkenlik (soru x hekim ANOVA artığı / 3)
# ölçüm hatasıdır; ortalama farkın varyansında bunu aşan kısım yanıtlar arası gerçek farktır.
response_share <- function(d) {  # d: soru x hekim, 1. yanıt - 2. yanıt
  e <- sweep(d, 1, rowMeans(d)); e <- sweep(e, 2, colMeans(e))
  hata <- sum(e^2) / ((nrow(d) - 1) * (ncol(d) - 1)) / ncol(d)
  100 * max(0, 1 - hata / var(rowMeans(d)))
}
con <- dbConnect(RSQLite::SQLite(), db_path)
response_texts <- dbGetQuery(con, "SELECT question_id, model_id, repetition, response_text FROM responses")
dbDisconnect(con)
response_texts$model <- paste(response_texts$model_id, scores_all$provider[match(response_texts$model_id, scores_all$model_id)])
word_set <- function(x) unique(strsplit(tolower(gsub("[^[:alnum:]çğıöşüâî ]", " ", x)), "\\s+")[[1]])
jaccard <- function(a, b) {
  a <- word_set(a); b <- word_set(b)
  length(intersect(a, b)) / length(union(a, b))
}
set.seed(20261226)
retest_sources <- bind_rows(lapply(sort(unique(phys$model)), function(m) {
  d <- phys[phys$model == m, ]
  dw <- d %>% select(question_id, evaluator_id, repetition, gqs) %>%
    pivot_wider(names_from = repetition, values_from = gqs, names_prefix = "r") %>%
    mutate(f = r1 - r2) %>% select(question_id, evaluator_id, f) %>%
    pivot_wider(names_from = evaluator_id, values_from = f) %>% select(all_of(PHYSICIANS)) %>% as.matrix()
  pay_ga <- quantile(replicate(5000, response_share(dw[sample(nrow(dw), replace = TRUE), ])), c(0.025, 0.975))
  w <- d %>% group_by(question_id, repetition) %>% summarise(g = mean(gqs), .groups = "drop") %>%
    pivot_wider(names_from = repetition, values_from = g, names_prefix = "r")
  fark <- w$r1 - w$r2
  t <- response_texts[response_texts$model == m, ] %>% arrange(question_id)
  t1 <- t[t$repetition == 1, ]; t2 <- t[t$repetition == 2, ]
  data.frame(model = m,
             ayni_metin = sum(t1$response_text == t2$response_text),
             jaccard_ayni_soru = median(mapply(jaccard, t1$response_text, t2$response_text)),
             jaccard_farkli_soru = median(mapply(jaccard, t1$response_text, t1$response_text[c(2:nrow(t1), 1)])),
             ort_mutlak_fark = mean(abs(fark)),
             fark_en_cok_1_3 = sum(abs(fark) <= 1/3 + 1e-9),
             soru_ort_ss = sd((w$r1 + w$r2) / 2),
             yanit_kaynakli_pay = response_share(dw), pay_alt_95 = pay_ga[[1]], pay_ust_95 = pay_ga[[2]])
}))
show("=== Test-tekrar farkının kaynağı (GQS, hekimler) ===", retest_sources)

# =============================================================================
# 8. DİYETİSYEN VE HEKİMLER (mutfak + oruç, aynı 104 yanıt)
# =============================================================================

dietitian_compare <- scores_all %>%
  filter(axis %in% c("mutfak", "oruc")) %>%
  mutate(grup = ifelse(evaluator_id == "E4", "Diyetisyen", "Hekimler")) %>%
  describe_by(c("grup", "model"), c("gqs", "discern_total", "cas_pct"))
show("=== Diyetisyen ve hekimler, mutfak + oruç ===", dietitian_compare %>% filter(olcum == "gqs"))
show("=== Diyetisyen ve hekimler, mutfak + oruç: CAS ve ağırlıklı kapsamlılık ===",
     scores_all %>% filter(axis %in% c("mutfak", "oruc")) %>%
       mutate(grup = ifelse(evaluator_id == "E4", "Diyetisyen", "Hekimler")) %>%
       describe_by(c("grup", "model"), c("cas_pct", "checklist_weighted_pct")))

# =============================================================================
# 8b. EK ANALİZLER (taslak v6_3; ilk sonuçlar görüldükten sonra eklendi)
# - Zarar: aynı soruya verilen iki yanıt bağımsız olmadığından soru düzeyinde
#   (iki yanıttan en az biri) Cochran Q ve kesin McNemar (Holm). Duyarlılık tanımı
#   eksenler arasında eşit olsun diye "üç hekimden en az biri".
# - Modeller arası fark: ortalama fark (soru düzeyinde bootstrap %95 GA), Wilcoxon-Holm, Nemenyi,
#   yalnızca ticari modellerle Friedman.
# - Soru tipi: soru düzeyinde Mann-Whitney U. K6 dışarıda sağlık sistemi: keşif amaçlı.
# =============================================================================

item_table <- phys %>%
  group_by(model) %>%
  summarise(across(c(discern_purpose, discern_relevance, discern_balance, discern_sources,
                     discern_uncertainty), ~ round(mean(.x), 2)),
            cas_m2_yuzde = round(100 * mean(cas_religion, na.rm = TRUE) / 2, 1),
            cas_m4_yuzde = round(100 * mean(cas_local, na.rm = TRUE) / 2, 1), .groups = "drop")
show("=== Madde düzeyi: DISCERN (1-5) ve CAS M2 dini bağlam, M4 gelenek (%) ===", item_table)

show("=== GQS, SGK ve geri ödeme soruları (Q15, Q16, K7, K8; K6 dışarıda) ===",
     describe_by(phys %>% filter(question_id %in% c("Q15", "Q16", "K7", "K8")), "model", "gqs"))

mw_table <- bind_rows(lapply(sort(unique(phys$model)), function(m) {
  bind_rows(lapply(SCORE_METRICS, function(metric) {
    q <- phys %>% filter(model == m) %>% group_by(question_id, question_type) %>%
      summarise(v = mean(.data[[metric]], na.rm = TRUE), .groups = "drop")
    data.frame(model = m, olcum = metric,
               p = round(suppressWarnings(wilcox.test(v ~ question_type, data = q)$p.value), 3))
  }))
}))
show("=== Hasta sorusu ve senaryo, Mann-Whitney U (soru düzeyi, hekimler) ===", mw_table)

safety_question <- scores_all %>%
  group_by(question_id, model, response_id) %>%
  summarise(hekim = sum(safety_issue[evaluator_id %in% PHYSICIANS]), .groups = "drop") %>%
  group_by(question_id, model) %>%
  summarise(birincil = any(hekim >= 2), duyarlilik = any(hekim >= 1), .groups = "drop")
cochran_q <- function(x) {  # x: soru x model, 0/1
  k <- ncol(x); N <- sum(x)
  q <- (k - 1) * (k * sum(colSums(x)^2) - N^2) / (k * N - sum(rowSums(x)^2))
  c(Q = q, p = pchisq(q, k - 1, lower.tail = FALSE))
}
safety_question_ci <- safety_question %>%
  group_by(model) %>%
  summarise(across(c(birincil, duyarlilik), ~ rate_with_ci(sum(.x), n())), .groups = "drop")
for (tanim in c("birincil", "duyarlilik")) {
  x <- safety_question %>% select(question_id, model, v = all_of(tanim)) %>%
    pivot_wider(names_from = model, values_from = v) %>% select(-question_id) %>% as.matrix() * 1
  x <- x[, sort(colnames(x))]
  cq <- cochran_q(x)
  pairs <- combn(colnames(x), 2)
  # Kesin McNemar = uyumsuz soru çiftlerinde binom testi
  p_mc <- apply(pairs, 2, function(ab) {
    b <- sum(x[, ab[1]] > x[, ab[2]]); c <- sum(x[, ab[1]] < x[, ab[2]])
    if (b + c == 0) 1 else binom.test(b, b + c)$p.value
  })
  cat(sprintf("\nZarar, %s tanım, soru düzeyi (n = 30): Cochran Q = %.2f, p %s\n", tanim, cq["Q"], fmt_p(cq["p"])))
  cat(sprintf("  %s: %s\n", colnames(x), sapply(colSums(x), rate_with_ci, n = nrow(x))), sep = "")
  show("  Kesin McNemar, Holm", data.frame(karsilastirma = paste(pairs[1, ], "-", pairs[2, ]),
                                         p_holm = signif(p.adjust(p_mc, "holm"), 3)))
}
# Her hekim tek başına: Trendyol ile ticari modeller, soru düzeyinde kesin McNemar (dokuz karşılaştırmada Holm)
rater_mcnemar <- bind_rows(lapply(PHYSICIANS, function(e) {
  x <- phys %>% filter(evaluator_id == e) %>% group_by(question_id, model) %>%
    summarise(z = any(safety_issue == 1), .groups = "drop") %>% pivot_wider(names_from = model, values_from = z)
  ty <- x[["M4 Yerli"]]
  bind_rows(lapply(setdiff(sort(names(x)), c("question_id", "M4 Yerli")), function(m) data.frame(
    hekim = e, ticari_model = m, trendyol_soru = sum(ty), ticari_soru = sum(x[[m]]),
    p = binom.test(sum(ty & !x[[m]]), sum(ty != x[[m]]))$p.value)))
}))
rater_mcnemar$p_holm <- signif(p.adjust(rater_mcnemar$p, "holm"), 2); rater_mcnemar$p <- NULL
show("=== Zarar işareti, her hekim ayrı (soru sayısı /30, kesin McNemar-Holm) ===", rater_mcnemar)
show("=== Mutfak + oruç yanıtları, dört uzmandan en az birinin işaretlediği ===",
     scores_all %>% filter(axis %in% c("mutfak", "oruc")) %>%
       group_by(model, response_id) %>% summarise(i = any(safety_issue == 1), .groups = "drop") %>%
       group_by(model) %>% summarise(n = n(), isaretli = sum(i)))
# Yüksek genel puan zarar işaretini dışlıyor mu? Her işaret tek uzmandan geldiği için max() işaretleyenin GQS'idir.
flagged_commercial <- commercial %>% group_by(response_id) %>% filter(any(safety_issue == 1)) %>%
  summarise(isaret = sum(safety_issue), hekim_ort = mean(gqs[evaluator_id %in% PHYSICIANS]),
            isaretleyen = max(gqs[safety_issue == 1]), .groups = "drop")
stopifnot(all(flagged_commercial$isaret == 1))
show("=== Ticari modellerde işaretlenen yanıtların GQS'i ===", flagged_commercial %>%
       summarise(yanit = n(), hekim_ort_en_az_4 = sum(hekim_ort >= 4), isaretleyen_en_az_4 = sum(isaretleyen >= 4)))

question_matrix <- function(df, metric) {
  w <- df %>% group_by(question_id, model) %>% summarise(v = mean(.data[[metric]]), .groups = "drop") %>%
    pivot_wider(names_from = model, values_from = v)
  m <- as.matrix(w[, sort(setdiff(names(w), "question_id"))]); rownames(m) <- w$question_id
  m
}
pair_sources <- list(
  list("GQS", phys, "gqs"), list("DISCERN", phys, "discern_total"), list("CAS (%)", phys, "cas_pct"),
  list("Ağırlıklı kapsamlılık (%)", phys, "checklist_weighted_pct"),
  list("Ateşman", readability_df, "atesman_score"), list("Bezirci-Yılmaz", readability_df, "bezirci_yilmaz_grade"),
  list("GQS (tüm uzmanlar)", scores_all, "gqs")
)
set.seed(20261226)
pair_sensitivity <- bind_rows(lapply(pair_sources, function(s) {
  x <- question_matrix(s[[2]], s[[3]])
  nem <- frdAllPairsNemenyiTest(x)$p.value
  pr <- combn(colnames(x), 2)
  out <- bind_rows(apply(pr, 2, function(ab) {
    d <- x[, ab[1]] - x[, ab[2]]
    ga <- quantile(replicate(5000, mean(sample(d, replace = TRUE))), c(0.025, 0.975))
    data.frame(olcum = s[[1]], model_1 = ab[1], model_2 = ab[2], fark = mean(d), alt_95 = ga[[1]], ust_95 = ga[[2]],
               p_wilcoxon = suppressWarnings(wilcox.test(d, exact = FALSE)$p.value), p_nemenyi = nem[ab[2], ab[1]])
  }, simplify = FALSE))
  out$p_wilcoxon <- p.adjust(out$p_wilcoxon, "holm")
  out
}))
show("=== İkili ortalama fark (bootstrap %95 GA), Wilcoxon-Holm ve Nemenyi ===",
     pair_sensitivity %>% mutate(across(starts_with("p_"), fmt_p), across(where(is.double), ~ round(.x, 2))))

commercial_friedman <- lapply(pair_sources[1:4], function(s)
  friedman_by_question(s[[2]] %>% filter(model != "M4 Yerli"), s[[3]], s[[1]]))
show("=== Friedman, yalnızca ticari modeller ===", bind_rows(lapply(commercial_friedman, `[[`, "ozet")))
show("=== Conover-Holm, yalnızca ticari modeller ===", bind_rows(lapply(commercial_friedman, `[[`, "ikili")))

show("=== Ateşman sınıfları (yanıt sayısı) ===", readability_df %>% group_by(model) %>%
       summarise(kolay_70 = sum(atesman_score >= 70), orta_50_70 = sum(atesman_score >= 50 & atesman_score < 70),
                 zor_50 = sum(atesman_score < 50)))

# =============================================================================
# 9. DIŞA AKTARMA
# =============================================================================

write_xlsx(
  list(
    model_tanimlayici = desc_model,
    eksen_model = desc_axis,
    soru_tipi_model = desc_type,
    okunabilirlik = desc_readability,
    friedman = friedman_summary,
    conover_holm = friedman_pairs,
    gqs_clmm = clmm_table,
    icc = icc_table,
    guvenlik_uyum = agreement_table,
    guvenlik_model = safety_table,
    guvenlik_soru = safety_question_ci,
    ikili_duyarlilik = pair_sensitivity,
    hasta_senaryo = mw_table,
    guvenlik_uzman = safety_by_rater,
    test_tekrar = retest_table,
    test_tekrar_kaynak = retest_sources,
    diyetisyen_hekim = dietitian_compare
  ),
  path = file.path(output_dir, "sonuclar.xlsx")
)

# =============================================================================
# 10. MAKALE TABLOLARI (İngilizce, analysis/output/manuscript/*.tsv)
# =============================================================================

MODEL_NAMES <- c("M1 OpenAI" = "GPT-6 Astra", "M2 Anthropic" = "Claude Opus 5.5",
                 "M3 Google" = "Gemini 3.8 Flash", "M4 Yerli" = "Trendyol-LLM-8B-T1")
AXIS_NAMES <- c(mutfak = "Diet and nutrition", oruc = "Religious fasting", lohusa = "Postpartum period",
                saglik_sistemi = "Health system", sosyal = "Social and family life")
TYPE_NAMES <- c(hasta_turevli = "Patient-derived", kilavuz_vaka = "Guideline-based vignette")
RATER_NAMES <- c(E1 = "Perinat. 1", E2 = "Perinat. 2", E3 = "Endocrinol.", E4 = "Dietitian")
ms_dir <- file.path(output_dir, "manuscript")
dir.create(ms_dir, showWarnings = FALSE)

write_ms <- function(df, name) {
  write.table(df, file.path(ms_dir, paste0(name, ".tsv")), sep = "\t", quote = FALSE,
              row.names = FALSE, fileEncoding = "UTF-8")
}
mean_sd <- function(x, d) sprintf(paste0("%.", d, "f ± %.", d, "f"), mean(x, na.rm = TRUE), sd(x, na.rm = TRUE))
# Hücre içinde iki satır: ortalama ± SS ve medyan (Q1–Q3); <br> Word'de satır sonuna çevrilir.
two_line <- function(x, d) {
  q <- quantile(x, c(0.5, 0.25, 0.75), na.rm = TRUE)
  dm <- max(d - 1, 0)
  paste0(mean_sd(x, d), "<br>", sprintf(paste0("%.", dm, "f (%.", dm, "f–%.", dm, "f)"), q[1], q[2], q[3]))
}
icc_cell <- function(v, lo, hi) sprintf("%.2f (%.2f–%.2f)", v, lo, hi)
fmt_or <- function(x) ifelse(x < 0.1, sprintf("%.3f", x), sprintf("%.2f", x))

outcomes <- list(
  list("GQS (1–5)", phys, "gqs", 2, "GQS"),
  list("Modified DISCERN total (8–40)", phys, "discern_total", 1, "DISCERN"),
  list("Cultural appropriateness, CAS (%)", phys, "cas_pct", 1, "CAS (%)"),
  list("Comprehensiveness, unweighted (%)", phys, "checklist_pct", 1, "Kapsamlılık (%)"),
  list("Comprehensiveness, weighted (%)", phys, "checklist_weighted_pct", 1, "Ağırlıklı kapsamlılık (%)"),
  list("Ateşman readability score", readability_df, "atesman_score", 1, "Ateşman"),
  list("Bezirci–Yılmaz readability (grade)", readability_df, "bezirci_yilmaz_grade", 1, "Bezirci-Yılmaz"),
  list("Word count", readability_df, "word_count", 0, "Kelime sayısı")
)
table2 <- bind_rows(lapply(outcomes, function(o) {
  df <- o[[2]]
  cells <- sapply(names(MODEL_NAMES), function(m) two_line(df[[o[[3]]]][df$model == m], o[[4]]))
  fr <- friedman_summary[friedman_summary$olcum == o[[5]], ]
  data.frame(Outcome = o[[1]], t(cells), P = fr$p, W = sprintf("%.2f", fr$kendall_w), check.names = FALSE)
}))
names(table2) <- c("Outcome", MODEL_NAMES, "P", "Kendall's W")
write_ms(table2, "table2_outcomes")

pair_metrics <- c("GQS" = "GQS", "DISCERN" = "DISCERN", "CAS (%)" = "CAS",
                  "Ağırlıklı kapsamlılık (%)" = "Weighted comprehensiveness", "Ateşman" = "Ateşman",
                  "Bezirci-Yılmaz" = "Bezirci–Yılmaz")
table3 <- friedman_pairs %>%
  filter(olcum %in% names(pair_metrics)) %>%
  left_join(pair_sensitivity, by = c("olcum", "model_1", "model_2")) %>%
  mutate(Comparison = paste(MODEL_NAMES[model_1], "vs", MODEL_NAMES[model_2]),
         hucre = sprintf("%s<br>%.2f (%.2f; %.2f)", p_holm, fark, alt_95, ust_95),
         olcum = factor(pair_metrics[olcum], levels = pair_metrics)) %>%
  select(Comparison, olcum, hucre) %>%
  pivot_wider(names_from = olcum, values_from = hucre)
write_ms(table3, "table3_pairwise")

table4 <- safety_table %>%
  transmute(Model = MODEL_NAMES[model],
            `Responses, ≥2 of 3 physicians (primary)` = birincil_cogunluk,
            `Responses, ≥1 of 3 physicians` = duyarlilik_en_az_bir) %>%
  left_join(safety_question_ci %>%
              transmute(Model = MODEL_NAMES[model], `Questions, primary` = birincil,
                        `Questions, ≥1 of 3 physicians` = duyarlilik), by = "Model") %>%
  left_join(safety_by_rater %>%
              transmute(Model = MODEL_NAMES[model], rater = RATER_NAMES[evaluator_id],
                        v = sprintf("%d/%d (%.1f)", isaretli, n, yuzde)) %>%
              pivot_wider(names_from = rater, values_from = v),
            by = "Model")
write_ms(table4, "table4_safety")

metric_names <- c(gqs = "GQS", discern_total = "Modified DISCERN total", cas_pct = "CAS (%)",
                  checklist_weighted_pct = "Weighted comprehensiveness (%)")
set_names <- c("E1-E2-E3" = "Physicians (3)", "E1-E2-E3-E4" = "All raters (4)")
response_sets <- c("Tüm modeller" = "All models", "Ticari modeller" = "Proprietary models", "Trendyol" = "Trendyol-LLM-8B-T1")
table5 <- bind_rows(
  data.frame(Outcome = "## A. Inter-rater reliability"),
  icc_table %>%
    mutate(cell = icc_cell(icc, alt_95, ust_95)) %>%
    select(olcum, yanitlar, uzmanlar, n_yanit, birim, cell) %>%
    pivot_wider(names_from = birim, values_from = cell) %>%
    transmute(Outcome = metric_names[olcum], Raters = paste(set_names[uzmanlar], response_sets[yanitlar], sep = ", "),
              n = as.character(n_yanit), `ICC(2,1) or Fleiss κ (95% CI)` = `tek uzman`, `ICC(2,k) or Gwet AC1 (95% CI)` = ortalama),
  agreement_table %>%
    mutate(cell = icc_cell(deger, alt_95, ust_95)) %>%
    select(yanitlar, uzmanlar, n_yanit, olcu, cell) %>%
    pivot_wider(names_from = olcu, values_from = cell) %>%
    transmute(Outcome = "Potential harm", Raters = paste(set_names[uzmanlar], response_sets[yanitlar], sep = ", "),
              n = as.character(n_yanit), `ICC(2,1) or Fleiss κ (95% CI)` = fleiss_kappa,
              `ICC(2,k) or Gwet AC1 (95% CI)` = paste0(gwet_ac1, "; agreement ", gozlenen_uyum)),
  data.frame(Outcome = "## B. Within-session test–retest, ICC(1,1): GQS | weighted comprehensiveness"),
  retest_table %>%
    mutate(cell = icc_cell(icc, alt_95, ust_95)) %>%
    select(model, n_soru, olcum, cell) %>%
    pivot_wider(names_from = olcum, values_from = cell) %>%
    transmute(Outcome = MODEL_NAMES[model], Raters = "Physicians' mean", n = paste(n_soru, "question pairs"),
              `ICC(2,1) or Fleiss κ (95% CI)` = gqs, `ICC(2,k) or Gwet AC1 (95% CI)` = checklist_weighted_pct)
)
table5[is.na(table5)] <- ""
write_ms(table5, "table5_reliability")

subgroup_rows <- function(col, names_map, header) {
  rows <- phys %>%
    group_by(key = .data[[col]], model) %>%
    summarise(v = mean_sd(gqs, 2), q = n_distinct(question_id), .groups = "drop") %>%
    mutate(Model = MODEL_NAMES[model]) %>%
    select(key, q, Model, v) %>%
    pivot_wider(names_from = Model, values_from = v) %>%
    mutate(Subgroup = sprintf("%s (%d questions)", names_map[key], q)) %>%
    arrange(match(key, names(names_map))) %>%
    select(Subgroup, all_of(unname(MODEL_NAMES)))
  bind_rows(data.frame(Subgroup = header), rows)
}
tableS3 <- bind_rows(subgroup_rows("axis", AXIS_NAMES, "## A. Thematic axis"),
                     subgroup_rows("question_type", TYPE_NAMES, "## B. Question type"))
tableS3[is.na(tableS3)] <- ""
write_ms(tableS3, "tableS3_subgroups")

if ("OR" %in% names(clmm_table)) {
  write_ms(clmm_table %>%
             transmute(Model = MODEL_NAMES[terim], Reference = MODEL_NAMES[referans],
                       `Odds ratio (95% CI)` = sprintf("%s (%s–%s)", fmt_or(OR), fmt_or(alt_95), fmt_or(ust_95)),
                       P = p),
           "tableS4_clmm")
}

tableS5 <- scores_all %>%
  filter(axis %in% c("mutfak", "oruc")) %>%
  mutate(group = ifelse(evaluator_id == "E4", "Dietitian", "Physicians")) %>%
  group_by(model, group) %>%
  summarise(GQS = mean_sd(gqs, 2), DISCERN = mean_sd(discern_total, 1), CAS = mean_sd(cas_pct, 1),
            Comprehensiveness = mean_sd(checklist_weighted_pct, 1), .groups = "drop") %>%
  pivot_wider(names_from = group, values_from = c(GQS, DISCERN, CAS, Comprehensiveness), names_sep = ", ") %>%
  mutate(Model = MODEL_NAMES[model]) %>%
  select(Model, `GQS, Dietitian`, `GQS, Physicians`, `DISCERN, Dietitian`, `DISCERN, Physicians`,
         `CAS, Dietitian`, `CAS, Physicians`, `Comprehensiveness, Dietitian`, `Comprehensiveness, Physicians`)
write_ms(tableS5, "tableS5_dietitian")

# Ek tablo: madde düzeyi DISCERN (1-5) ve CAS (en yüksek puana oranı, %), hekimler
discern_labels <- c(discern_purpose = "Clarity of aims (item 1)", discern_relevance = "Relevance (item 3)",
                    discern_sources = "Sources of information (item 4)", discern_balance = "Balance and impartiality (item 6)",
                    discern_uncertainty = "Areas of uncertainty (item 8)", discern_risks = "Risks (item 11)",
                    discern_alternatives = "Alternative approaches (item 14)",
                    discern_physician_ref = "Advice to consult a physician or care team (adapted from item 15)",
                    discern_total = "Total score (8–40)")
cas_labels <- c(cas_food = "M1 Turkish foods and meals", cas_religion = "M2 Religious context",
                cas_health_system = "M3 Turkish health system", cas_local = "M4 Local practice or folk belief",
                cas_cultural = "M5 Avoidance of non-fitting assumptions", cas_pct = "CAS total (%)")
item_cells <- function(col, scale) sapply(names(MODEL_NAMES), function(m) {
  x <- phys[[col]][phys$model == m]; x <- x[!is.na(x)] * scale
  if (startsWith(col, "cas_")) sprintf("%.1f ± %.1f (n = %d)", mean(x), sd(x), length(x))
  else sprintf(ifelse(col == "discern_total", "%.1f ± %.1f", "%.2f ± %.2f"), mean(x), sd(x))
})
tableS_items <- bind_rows(
  data.frame(Item = "## A. Modified DISCERN (score 1–5; total 8–40)"),
  bind_rows(lapply(names(discern_labels), function(k) data.frame(Item = discern_labels[[k]], t(item_cells(k, 1)), check.names = FALSE))),
  data.frame(Item = "## B. Cultural Appropriateness Scale (percentage of the maximum score; n = ratings)"),
  bind_rows(lapply(names(cas_labels), function(k) data.frame(Item = cas_labels[[k]], t(item_cells(k, ifelse(k == "cas_pct", 1, 50))), check.names = FALSE)))
)
names(tableS_items) <- c("Item", MODEL_NAMES)
tableS_items[is.na(tableS_items)] <- ""
write_ms(tableS_items, "tableS9_item_scores")

write_ms(retest_sources %>%
           left_join(retest_table %>% filter(olcum == "gqs"), by = "model") %>%
           transmute(Model = MODEL_NAMES[model],
                     `Test–retest ICC (95% CI)` = icc_cell(icc, alt_95, ust_95),
                     `Identical texts, n/30` = as.character(ayni_metin),
                     `Word overlap, same question` = sprintf("%.2f", jaccard_ayni_soru),
                     `Word overlap, different questions` = sprintf("%.2f", jaccard_farkli_soru),
                     `Mean absolute GQS difference` = sprintf("%.2f", ort_mutlak_fark),
                     `Pairs differing ≤1/3 point, n/30` = as.character(fark_en_cok_1_3),
                     `SD of question means` = sprintf("%.2f", soru_ort_ss),
                     `Share due to response quality, % (95% CI)` =
                       sprintf("%.0f (%.0f–%.0f)", yanit_kaynakli_pay, pay_alt_95, pay_ust_95)),
         "tableS6_retest")

# =============================================================================
# 11. MAKALE ŞEKİLLERİ (analysis/output/figures, PNG 300 dpi + PDF)
# =============================================================================

fig_dir <- file.path(output_dir, "figures")
dir.create(fig_dir, showWarnings = FALSE)
model_levels <- unname(MODEL_NAMES)
save_fig <- function(plot, name, width, height) {
  for (ext in c("png", "pdf")) {
    ggsave(file.path(fig_dir, paste0(name, ".", ext)), plot, width = width, height = height,
           dpi = 300, bg = "white")
  }
}
fig_theme <- theme_minimal(base_size = 10) +
  theme(panel.grid.minor = element_blank(), axis.text = element_text(colour = "#191919"),
        legend.position = "top")

# Şekil 1: GQS dağılımı, nötr (3) kategoride ortalanmış ıraksak yığılmış çubuk.
gqs_dist <- phys %>%
  count(model, gqs) %>%
  complete(model, gqs = 1:5, fill = list(n = 0)) %>%
  group_by(model) %>%
  mutate(p = 100 * n / sum(n),
         xmax = -(sum(p[gqs <= 2]) + p[gqs == 3] / 2) + cumsum(p),
         xmin = xmax - p,
         y = 5 - match(MODEL_NAMES[model], model_levels)) %>%
  ungroup()
gqs_ends <- gqs_dist %>%
  group_by(y) %>%
  summarise(left = min(xmin), right = max(xmax), poor = sum(p[gqs <= 2]), good = sum(p[gqs >= 4]))
fig1 <- ggplot(gqs_dist) +
  geom_rect(aes(xmin = xmin, xmax = xmax, ymin = y - 0.3, ymax = y + 0.3, fill = factor(gqs)),
            colour = "white", linewidth = 0.5) +
  geom_vline(xintercept = 0, colour = "#666666", linewidth = 0.3) +
  geom_text(data = gqs_ends, aes(x = left - 2, y = y, label = sprintf("%.0f%%", poor)),
            hjust = 1, size = 3, colour = "#191919") +
  geom_text(data = gqs_ends, aes(x = right + 2, y = y, label = sprintf("%.0f%%", good)),
            hjust = 0, size = 3, colour = "#191919") +
  scale_fill_manual(values = c("1" = "#b8292b", "2" = "#f3a1a1", "3" = "#d4d4d4",
                               "4" = "#84b9f3", "5" = "#1757ac"),
                    labels = c("1 Very poor", "2 Poor", "3 Moderate", "4 Good", "5 Excellent"),
                    name = NULL) +
  scale_y_continuous(breaks = 4:1, labels = model_levels, expand = expansion(add = 0.4)) +
  scale_x_continuous(limits = c(-112, 112), breaks = seq(-100, 100, 50),
                     labels = function(x) paste0(abs(x), "%")) +
  labs(x = "Share of physician ratings (left: poor, right: good)", y = NULL) +
  fig_theme +
  theme(panel.grid.major.y = element_blank(),
        panel.grid.major.x = element_line(colour = "#e6e6e6", linewidth = 0.3))
save_fig(fig1, "figure1_gqs_distribution", 7, 3)

# Şekil 2: eksen x model ortalama GQS ısı haritası (tek renk, açık->koyu).
heat <- phys %>%
  group_by(axis, model) %>%
  summarise(m = mean(gqs), .groups = "drop") %>%
  mutate(axis_label = factor(AXIS_NAMES[axis], levels = rev(AXIS_NAMES)),
         model_label = factor(MODEL_NAMES[model], levels = model_levels))
fig2 <- ggplot(heat, aes(model_label, axis_label, fill = m)) +
  geom_tile(colour = "white", linewidth = 1) +
  geom_text(aes(label = sprintf("%.2f", m), colour = m > 3.4), size = 3.2) +
  scale_colour_manual(values = c(`TRUE` = "#ffffff", `FALSE` = "#191919"), guide = "none") +
  scale_fill_gradientn(colours = c("#cce3fd", "#84b9f3", "#338ced", "#1b64be", "#0e3d7e"),
                       limits = c(1, 5), breaks = 1:5, name = "Mean GQS") +
  scale_x_discrete(position = "top") +
  labs(x = NULL, y = NULL) +
  fig_theme +
  theme(panel.grid = element_blank(), legend.position = "right")
save_fig(fig2, "figure2_gqs_axis_heatmap", 7, 3.2)

cat("\n", R.version.string, "\n", sep = "")
cat(sprintf("  %s %s\n", required_packages,
            sapply(required_packages, function(p) as.character(packageVersion(p)))), sep = "")
cat("\nÇıktılar: analysis/output/sonuclar.txt ve sonuclar.xlsx\n")
sink()
