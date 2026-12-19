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
#   Duyarlılık: dört uzmandan herhangi biri işaretlediyse var.
# - Modeller arası fark: her soru bir blok (n = 30); değer, o soru-model ikilisinde
#   iki tekrar ve üç hekimin ortalamasıdır. Friedman, ardından Conover post-hoc
#   ve Holm düzeltmesi. Etki büyüklüğü Kendall W.
# - GQS sıralı ölçek olduğundan düzeltilmiş model, sıralı karma modeldir (clmm):
#   soru ve yanıt rastgele, uzman sabit etki.
# - Uzmanlar arası uyum: ICC, iki yönlü, mutlak uyum; tek uzman ve ortalama.
#   Güvenlik (evet/hayır) için Fleiss kappa.
# - Test-tekrar test: her modelde 1. ve 2. tekrarın hekim ortalaması GQS'i, ICC.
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

clmm_table <- tryCatch({
  phys$gqs_ord <- factor(phys$gqs, levels = 1:5, ordered = TRUE)
  fit <- clmm(gqs_ord ~ model + evaluator_id + (1 | question_id) + (1 | response_id),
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

icc_rows <- function(raters, metric) {
  wide <- rater_wide(scores_all, raters, metric)
  bind_rows(lapply(c("single", "average"), function(unit) {
    r <- icc(wide, model = "twoway", type = "agreement", unit = unit)
    data.frame(olcum = metric, uzmanlar = paste(raters, collapse = "-"), n_yanit = r$subjects,
               birim = ifelse(unit == "single", "tek uzman", "ortalama"),
               icc = round(r$value, 3), alt_95 = round(r$lbound, 3), ust_95 = round(r$ubound, 3))
  }))
}

icc_table <- bind_rows(lapply(SCORE_METRICS[1:4], function(metric) {
  bind_rows(icc_rows(PHYSICIANS, metric), icc_rows(ALL_RATERS, metric))
}))
show("=== ICC (iki yönlü, mutlak uyum) ===", icc_table)

kappa_table <- bind_rows(lapply(list(PHYSICIANS, ALL_RATERS), function(raters) {
  k <- kappam.fleiss(as.matrix(rater_wide(scores_all, raters, "safety_issue")))
  data.frame(uzmanlar = paste(raters, collapse = "-"), n_yanit = k$subjects,
             kappa = round(k$value, 3), p = fmt_p(k$p.value))
}))
show("=== Güvenlik sorunu, Fleiss kappa ===", kappa_table)

# =============================================================================
# 6. GÜVENLİK SORUNU ORANLARI
# =============================================================================

safety_response <- scores_all %>%
  group_by(response_id, model) %>%
  summarise(hekim_isaret = sum(safety_issue[evaluator_id %in% PHYSICIANS]),
            herhangi = any(safety_issue == 1), .groups = "drop") %>%
  mutate(cogunluk = hekim_isaret >= 2)

rate_with_ci <- function(x, n) {
  ci <- binom.test(x, n)$conf.int
  sprintf("%d/%d (%.1f%%; 95%% CI %.1f–%.1f)", x, n, 100 * x / n, 100 * ci[1], 100 * ci[2])
}
safety_table <- safety_response %>%
  group_by(model) %>%
  summarise(n = n(), cogunluk_n = sum(cogunluk), herhangi_n = sum(herhangi), .groups = "drop") %>%
  mutate(birincil_cogunluk = mapply(rate_with_ci, cogunluk_n, n),
         duyarlilik_herhangi = mapply(rate_with_ci, herhangi_n, n))
safety_fisher <- fisher.test(table(safety_response$model, safety_response$cogunluk))
safety_by_rater <- scores_all %>%
  group_by(evaluator_id, model) %>%
  summarise(n = n(), isaretli = sum(safety_issue), yuzde = round(100 * mean(safety_issue), 1),
            .groups = "drop")
show("=== Güvenlik sorunu (yanıt başına) ===", safety_table %>% select(model, birincil_cogunluk, duyarlilik_herhangi))
cat(sprintf("Fisher kesin testi (çoğunluk kuralı, 4 model): p %s\n", fmt_p(safety_fisher$p.value)))
show("=== Güvenlik işaretleme oranı, uzman x model ===", safety_by_rater)

# =============================================================================
# 7. TEST-TEKRAR TEST (1. ve 2. tekrar)
# =============================================================================

retest_table <- phys %>%
  group_by(model, question_id, repetition) %>%
  summarise(gqs = mean(gqs), .groups = "drop") %>%
  pivot_wider(names_from = repetition, values_from = gqs, names_prefix = "tekrar_") %>%
  group_by(model) %>%
  group_modify(~ {
    r <- icc(.x[, c("tekrar_1", "tekrar_2")], model = "twoway", type = "agreement", unit = "single")
    data.frame(n_soru = r$subjects, icc = round(r$value, 3),
               alt_95 = round(r$lbound, 3), ust_95 = round(r$ubound, 3))
  }) %>%
  ungroup()
show("=== Test-tekrar test, GQS (ICC, tek ölçüm) ===", retest_table)

# Düşük ICC'nin kaynağı: iki yanıtın kalitesi mi farklı, yoksa uzman ölçüm hatası mı?
# Aynı yanıtı üç hekimin farklı puanlamasından gelen hata varyansı (yanıt + uzman
# iki yönlü ANOVA artığı) üç hekim ortalamasında σ²/3 olur. İki yanıt aynı kalitede
# olsaydı tekrar farkının varyansı 2σ²/3 beklenirdi; fazlası yanıtlar arası gerçek farktır.
con <- dbConnect(RSQLite::SQLite(), db_path)
response_texts <- dbGetQuery(con, "SELECT question_id, model_id, repetition, response_text FROM responses")
dbDisconnect(con)
response_texts$model <- paste(response_texts$model_id, scores_all$provider[match(response_texts$model_id, scores_all$model_id)])
word_set <- function(x) unique(strsplit(tolower(gsub("[^[:alnum:]çğıöşüâî ]", " ", x)), "\\s+")[[1]])
jaccard <- function(a, b) {
  a <- word_set(a); b <- word_set(b)
  length(intersect(a, b)) / length(union(a, b))
}
retest_sources <- bind_rows(lapply(sort(unique(phys$model)), function(m) {
  d <- phys[phys$model == m, ]
  rater_var <- summary(aov(gqs ~ factor(response_id) + evaluator_id, data = d))[[1]]["Residuals", "Mean Sq"]
  w <- d %>% group_by(question_id, repetition) %>% summarise(g = mean(gqs), .groups = "drop") %>%
    pivot_wider(names_from = repetition, values_from = g, names_prefix = "r")
  fark <- w$r1 - w$r2
  yanit_var <- max(0, (var(fark) - 2 * rater_var / 3) / 2)
  t <- response_texts[response_texts$model == m, ] %>% arrange(question_id)
  t1 <- t[t$repetition == 1, ]; t2 <- t[t$repetition == 2, ]
  data.frame(model = m,
             ayni_metin = sum(t1$response_text == t2$response_text),
             jaccard_ayni_soru = median(mapply(jaccard, t1$response_text, t2$response_text)),
             jaccard_farkli_soru = median(mapply(jaccard, t1$response_text, t1$response_text[c(2:nrow(t1), 1)])),
             ort_mutlak_fark = mean(abs(fark)),
             fark_en_cok_1_3 = sum(abs(fark) <= 1/3 + 1e-9),
             soru_ort_ss = sd((w$r1 + w$r2) / 2),
             yanit_kaynakli_pay = 100 * yanit_var / (yanit_var + rater_var / 3))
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
    guvenlik_kappa = kappa_table,
    guvenlik_model = safety_table,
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
                  "Kapsamlılık (%)" = "Comprehensiveness", "Ateşman" = "Ateşman",
                  "Bezirci-Yılmaz" = "Bezirci–Yılmaz")
table3 <- friedman_pairs %>%
  filter(olcum %in% names(pair_metrics)) %>%
  mutate(Comparison = paste(MODEL_NAMES[model_1], "vs", MODEL_NAMES[model_2]),
         olcum = factor(pair_metrics[olcum], levels = pair_metrics)) %>%
  select(Comparison, olcum, p_holm) %>%
  pivot_wider(names_from = olcum, values_from = p_holm)
write_ms(table3, "table3_pairwise")

table4 <- safety_table %>%
  transmute(Model = MODEL_NAMES[model],
            `Flagged by ≥2 of 3 physicians (primary)` = birincil_cogunluk,
            `Flagged by any rater` = duyarlilik_herhangi) %>%
  left_join(safety_by_rater %>%
              transmute(Model = MODEL_NAMES[model], rater = RATER_NAMES[evaluator_id],
                        v = sprintf("%d/%d (%.1f)", isaretli, n, yuzde)) %>%
              pivot_wider(names_from = rater, values_from = v),
            by = "Model")
write_ms(table4, "table4_safety")

metric_names <- c(gqs = "GQS", discern_total = "Modified DISCERN total", cas_pct = "CAS (%)",
                  checklist_pct = "Comprehensiveness (%)")
set_names <- c("E1-E2-E3" = "Physicians (3)", "E1-E2-E3-E4" = "All raters (4)")
table5 <- bind_rows(
  data.frame(Outcome = "## A. Inter-rater reliability"),
  icc_table %>%
    mutate(cell = icc_cell(icc, alt_95, ust_95)) %>%
    select(olcum, uzmanlar, n_yanit, birim, cell) %>%
    pivot_wider(names_from = birim, values_from = cell) %>%
    transmute(Outcome = metric_names[olcum], Raters = set_names[uzmanlar],
              `Responses, n` = as.character(n_yanit), `ICC, single (95% CI)` = `tek uzman`,
              `ICC, average (95% CI)` = ortalama),
  kappa_table %>%
    transmute(Outcome = "Potentially harmful content, Fleiss κ", Raters = set_names[uzmanlar],
              `Responses, n` = as.character(n_yanit), `ICC, single (95% CI)` = sprintf("κ = %.2f", kappa),
              `ICC, average (95% CI)` = "–"),
  data.frame(Outcome = "## B. Test–retest reliability of GQS (first vs second response)"),
  retest_table %>%
    transmute(Outcome = MODEL_NAMES[model], Raters = "Physicians' mean",
              `Responses, n` = paste(n_soru, "question pairs"),
              `ICC, single (95% CI)` = icc_cell(icc, alt_95, ust_95), `ICC, average (95% CI)` = "–")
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
tableS1 <- bind_rows(subgroup_rows("axis", AXIS_NAMES, "## A. Thematic axis"),
                     subgroup_rows("question_type", TYPE_NAMES, "## B. Question type"))
tableS1[is.na(tableS1)] <- ""
write_ms(tableS1, "tableS1_subgroups")

if ("OR" %in% names(clmm_table)) {
  write_ms(clmm_table %>%
             transmute(Model = MODEL_NAMES[terim], Reference = MODEL_NAMES[referans],
                       `Odds ratio (95% CI)` = sprintf("%s (%s–%s)", fmt_or(OR), fmt_or(alt_95), fmt_or(ust_95)),
                       P = p),
           "tableS2_clmm")
}

tableS3 <- scores_all %>%
  filter(axis %in% c("mutfak", "oruc")) %>%
  mutate(group = ifelse(evaluator_id == "E4", "Dietitian", "Physicians")) %>%
  group_by(model, group) %>%
  summarise(GQS = mean_sd(gqs, 2), DISCERN = mean_sd(discern_total, 1), CAS = mean_sd(cas_pct, 1),
            .groups = "drop") %>%
  pivot_wider(names_from = group, values_from = c(GQS, DISCERN, CAS), names_sep = ", ") %>%
  mutate(Model = MODEL_NAMES[model]) %>%
  select(Model, `GQS, Dietitian`, `GQS, Physicians`, `DISCERN, Dietitian`, `DISCERN, Physicians`,
         `CAS, Dietitian`, `CAS, Physicians`)
write_ms(tableS3, "tableS3_dietitian")

write_ms(retest_sources %>%
           left_join(retest_table, by = "model") %>%
           transmute(Model = MODEL_NAMES[model],
                     `Test–retest ICC (95% CI)` = icc_cell(icc, alt_95, ust_95),
                     `Identical texts, n/30` = as.character(ayni_metin),
                     `Word overlap, same question` = sprintf("%.2f", jaccard_ayni_soru),
                     `Word overlap, different questions` = sprintf("%.2f", jaccard_farkli_soru),
                     `Mean absolute GQS difference` = sprintf("%.2f", ort_mutlak_fark),
                     `Pairs differing ≤1/3 point, n/30` = as.character(fark_en_cok_1_3),
                     `SD of question means` = sprintf("%.2f", soru_ort_ss),
                     `Share due to response quality (%)` = sprintf("%.0f", yanit_kaynakli_pay)),
         "tableS4_retest")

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
