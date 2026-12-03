%% ========================================================================
%  PRÁCTICA 6: Caracterización Metrológica de Latencia Digital y 
%  Concordancia Temporal en Fotopletismografía (MAX30102 vs. Biopac SS4LA)
%  Versión corregida con filtros Butterworth en Secciones de Segundo Orden (SOS)
%  ========================================================================
clear; clc; close all;

%% 1. Configuración de Archivos y Parámetros Globales
fs = 1000;                           % Frecuencia objetivo uniforme (1000 Hz)
auto_polaridad = true;               % Alinea automáticamente polaridad MAX30102 vs Biopac

% Emparejamiento exacto: {Etiqueta, Archivo_Biopac_TXT, Archivo_MAX30102_CSV}
pares = {
    'REG1', 'P1_ACM_SUJ03_REG1.txt',  'P1_ACM_SUJ03_REG1.csv';
    'REG2', 'P1_ACM_SUJ03_REG2.txt', 'P1_ACM_SUJ03_REG2.csv'
};

% Parámetros para PSD de Welch (Ventanas Hanning de 4 s, 50% traslape)
duracion_ventana_s = 4;
N_ventana          = duracion_ventana_s * fs;   % 4000 muestras
N_traslape         = N_ventana / 2;             % 2000 muestras (50%)
N_fft              = N_ventana;                 % 4000 puntos FFT
ventana_hann       = hanning(N_ventana);

% Diseño estable en Secciones de Segundo Orden (SOS) para evitar RCOND ~ 1e-16:
% 1) Filtro pasa-banda Butterworth 4.º orden (0.5 - 15 Hz) para PPG
[z_ppg, p_ppg, k_ppg] = butter(4, [0.5 15] / (fs/2), 'bandpass');
[sos_ppg, g_ppg]      = zp2sos(z_ppg, p_ppg, k_ppg);

% 2) Filtro pasa-banda Butterworth 4.º orden (0.5 - 35 Hz) para picos R en ECG
[z_ecg, p_ecg, k_ecg] = butter(4, [0.5 35] / (fs/2), 'bandpass');
[sos_ecg, g_ecg]      = zp2sos(z_ecg, p_ecg, k_ecg);

% Estructura para almacenar métricas comparativas entre REG1 y REG2
resumen = struct();

%% 2. Bucle Principal de Procesamiento Independiente (REG1 y REG2)
for r = 1:size(pares, 1)
    tag         = pares{r, 1};
    archivo_txt = pares{r, 2};
    archivo_csv = pares{r, 3};

    fprintf('\n====================================================================\n');
    fprintf(' PROCESANDO %s | Biopac: %s | MAX30102: %s\n', tag, archivo_txt, archivo_csv);
    fprintf('====================================================================\n');

    if ~isfile(archivo_txt) || ~isfile(archivo_csv)
        error('No se encontró "%s" o "%s" en la carpeta actual de MATLAB.', archivo_txt, archivo_csv);
    end

    %% --- A. Lectura de Datos Crudos ---
    datos_bio = rmmissing(readmatrix(archivo_txt));
    if size(datos_bio, 2) < 4
        datos_bio = rmmissing(readmatrix(archivo_txt, 'NumHeaderLines', 13));
    end
    datos_max = readtable(archivo_csv);

    % Detectar automáticamente si la columna 1 de Biopac está en minutos o en segundos
    if median(diff(datos_bio(:, 1))) < 1e-4
        t_bio = datos_bio(:, 1) * 60;   % Minutos -> Segundos
    else
        t_bio = datos_bio(:, 1);        % Ya en segundos (paso 0.001 s)
    end
    ecg_bio  = datos_bio(:, 2);         % CH1: ECG [mV]
    ppg_bio  = datos_bio(:, 3);         % CH2: PPG SS4LA [mV]
    trig_bio = datos_bio(:, 4);         % CH3: Trigger [mV]

    %% --- B. Detección Automática de Trigger en Alto y Recorte ---
    % 1) Recorte automático en Biopac (.txt)
    umbral_bio  = (max(trig_bio) + min(trig_bio)) / 2;
    alto_bio    = trig_bio > umbral_bio;
    cambios_bio = diff([0; alto_bio; 0]);
    subidas_bio = find(cambios_bio == 1);
    bajadas_bio = find(cambios_bio == -1) - 1;

    [~, idx_pulso_bio] = max(bajadas_bio - subidas_bio);
    ini_bio = subidas_bio(idx_pulso_bio);
    fin_bio = bajadas_bio(idx_pulso_bio);

    t_bio_rec   = t_bio(ini_bio:fin_bio) - t_bio(ini_bio);
    ecg_bio_rec = ecg_bio(ini_bio:fin_bio);
    ppg_bio_rec = ppg_bio(ini_bio:fin_bio);

    % 2) Recorte automático en MAX30102 (.csv)
    trig_max = datos_max.Trigger;
    if max(trig_max) == min(trig_max)
        ini_max = 1;
        fin_max = height(datos_max);
    else
        umbral_max  = (max(trig_max) + min(trig_max)) / 2;
        alto_max    = trig_max > umbral_max;
        cambios_max = diff([0; alto_max; 0]);
        subidas_max = find(cambios_max == 1);
        bajadas_max = find(cambios_max == -1) - 1;

        [~, idx_pulso_max] = max(bajadas_max - subidas_max);
        ini_max = subidas_max(idx_pulso_max);
        fin_max = bajadas_max(idx_pulso_max);
    end

    t_max_rec  = (datos_max.Tiempo_us(ini_max:fin_max) - datos_max.Tiempo_us(ini_max)) / 1e6;
    ppg_ir_rec = double(datos_max.PPG_IR_MAX30102(ini_max:fin_max));

    % Asegurar marcas de tiempo estrictamente crecientes antes de spline
    [t_max_rec, idx_unicos] = unique(t_max_rec, 'stable');
    ppg_ir_rec = ppg_ir_rec(idx_unicos);

    % Diagnóstico de rango dinámico crudo del MAX30102 (40% - 75% de 18 bits)
    pct_rango = 100 * mean(ppg_ir_rec) / 262144;
    fprintf('Nivel DC crudo MAX30102 : %.0f cuentas (%.1f%% de 2^18; ideal 40%%-75%%)\n', ...
            mean(ppg_ir_rec), pct_rango);

    %% --- C. Alineación y Remuestreo Cúbico (Spline) a 1000 Hz ---
    duracion_comun = min(t_bio_rec(end), t_max_rec(end));
    t_sync         = (0 : 1/fs : duracion_comun)';

    ecg_sync     = interp1(t_bio_rec, ecg_bio_rec, t_sync, 'linear');
    ppg_bio_sync = interp1(t_bio_rec, ppg_bio_rec, t_sync, 'linear');
    ppg_max_sync = interp1(t_max_rec, ppg_ir_rec,  t_sync, 'spline');

    fprintf('Ventana sincronizada    : %.2f s (%d muestras a %d Hz)\n', ...
            duracion_comun, length(t_sync), fs);

    %% --- D. Control de Calidad de Señal (SNR por PSD de Welch) ---
    ecg_sin_dc     = detrend(ecg_sync);
    ppg_bio_sin_dc = detrend(ppg_bio_sync);
    ppg_max_sin_dc = detrend(ppg_max_sync);

    [Pxx_ecg, f]     = pwelch(ecg_sin_dc,     ventana_hann, N_traslape, N_fft, fs);
    [Pxx_ppg_bio, ~] = pwelch(ppg_bio_sin_dc, ventana_hann, N_traslape, N_fft, fs);
    [Pxx_ppg_max, ~] = pwelch(ppg_max_sin_dc, ventana_hann, N_traslape, N_fft, fs);

    % Canal ECG: Señal [0.5 - 35 Hz], Ruido [40 - 100 Hz]
    P_sig_ecg  = bandpower(Pxx_ecg, f, [0.5 35],  'psd');
    P_noi_ecg  = bandpower(Pxx_ecg, f, [40 100],  'psd');
    P_60hz_ecg = bandpower(Pxx_ecg, f, [59 61],   'psd');
    SNR_ecg_dB = 10 * log10(P_sig_ecg / P_noi_ecg);

    % Canal PPG Biopac (SS4LA): Señal [0.5 - 12 Hz], Ruido [15 - 35 Hz]
    P_sig_bio      = bandpower(Pxx_ppg_bio, f, [0.5 12], 'psd');
    P_noi_bio      = bandpower(Pxx_ppg_bio, f, [15 35],  'psd');
    SNR_ppg_bio_dB = 10 * log10(P_sig_bio / P_noi_bio);

    % Canal PPG MAX30102 (IR): Señal [0.5 - 12 Hz], Ruido [15 - 35 Hz]
    P_sig_max      = bandpower(Pxx_ppg_max, f, [0.5 12], 'psd');
    P_noi_max      = bandpower(Pxx_ppg_max, f, [15 35],  'psd');
    SNR_ppg_max_dB = 10 * log10(P_sig_max / P_noi_max);

    fprintf('--- Resultados de Calidad de Señal (SNR) ---\n');
    fprintf('SNR ECG (Biopac SS2L)   : %.2f dB (Potencia 60 Hz = %.2f%% de señal ECG)\n', ...
            SNR_ecg_dB, 100 * P_60hz_ecg / P_sig_ecg);
    fprintf('SNR PPG (Biopac SS4LA)  : %.2f dB\n', SNR_ppg_bio_dB);
    fprintf('SNR PPG (MAX30102 IR)   : %.2f dB\n', SNR_ppg_max_dB);

    if (SNR_ppg_bio_dB < 12) || (SNR_ppg_max_dB < 12)
        warning('REGISTRO RECHAZADO (%s): Al menos un canal PPG tiene SNR < 12 dB. Repetir adquisición.', tag);
    else
        fprintf('ESTADO (%s): Registro ACEPTADO (SNR >= 12 dB en ambos canales ópticos).\n', tag);
    end

    %% --- E. Acondicionamiento de Fase Cero (SOS + filtfilt) y Primera Derivada ---
    ppg_bio_filt = filtfilt(sos_ppg, g_ppg, ppg_bio_sin_dc);
    ppg_max_filt = filtfilt(sos_ppg, g_ppg, ppg_max_sin_dc);

    % Verificación automática de polaridad sistólica (bidireccional, coherente con desfases +/-)
    if auto_polaridad
        idx_est = (t_sync >= 2) & (t_sync <= duracion_comun - 2);
        [r_pos, ~] = xcorr(ppg_max_filt(idx_est),  ppg_bio_filt(idx_est), round(0.10 * fs), 'normalized');
        [r_neg, ~] = xcorr(-ppg_max_filt(idx_est), ppg_bio_filt(idx_est), round(0.10 * fs), 'normalized');
        if max(r_neg) > max(r_pos)
            ppg_max_filt = -ppg_max_filt;
            fprintf('Polaridad MAX30102      : Invertida automáticamente para alinear picos sistólicos con Biopac.\n');
        else
            fprintf('Polaridad MAX30102      : Directa (picos sistólicos alineados con Biopac).\n');
        end
    end

    % Primera derivada temporal normalizada (dPPG/dt) usando escala robusta (percentil 99.5)
    dPPG_bio_raw = gradient(ppg_bio_filt, 1/fs);
    dPPG_max_raw = gradient(ppg_max_filt, 1/fs);

    escala_d_bio = prctile(abs(dPPG_bio_raw(t_sync >= 1 & t_sync <= duracion_comun - 1)), 99.5);
    escala_d_max = prctile(abs(dPPG_max_raw(t_sync >= 1 & t_sync <= duracion_comun - 1)), 99.5);

    dPPG_Biopac = dPPG_bio_raw / escala_d_bio;
    dPPG_MAX    = dPPG_max_raw / escala_d_max;

    %% --- F. Latencia (tau_media) y Jitter (sigma_tau) en 12 Ventanas de 10 s ---
    N_win_10s    = 10 * fs;
    num_ventanas = min(12, floor((length(t_sync) + 10) / N_win_10s));
    tau_k        = nan(num_ventanas, 1);
    corr_max_k   = nan(num_ventanas, 1);

    for k = 1:num_ventanas
        idx_ini = (k - 1) * N_win_10s + 1;
        idx_fin = min(k * N_win_10s, length(t_sync));

        seg_max = dPPG_MAX(idx_ini:idx_fin);
        seg_bio = dPPG_Biopac(idx_ini:idx_fin);

        [R_xy, lags] = xcorr(seg_max, seg_bio, 'normalized');

        % Buscar el desfase diferencial real en una ventana bidireccional de +/- 60 ms
        mascara_lag = (lags >= -round(0.06 * fs)) & (lags <= round(0.06 * fs));
        R_sub       = R_xy(mascara_lag);
        lags_sub    = lags(mascara_lag);

        [corr_max_k(k), idx_pico] = max(R_sub);
        tau_k(k)                  = lags_sub(idx_pico) / fs;   % Desfase en segundos
    end

    tau_latencia = mean(tau_k, 'omitnan');         % Desfase determinista medio (s)
    sigma_tau    = std(tau_k, 'omitnan');          % Jitter temporal (s)

    fprintf('--- Latencia Digital y Jitter (%d ventanas de 10 s) ---\n', num_ventanas);
    fprintf('Correlación cruzada med.: %.3f (1.0 = forma de onda idéntica)\n', mean(corr_max_k, 'omitnan'));
    fprintf('Latencia media (tau)    : %.2f ms\n', tau_latencia * 1000);
    fprintf('Jitter (sigma_tau)      : %.2f ms\n', sigma_tau * 1000);

    %% --- G. Cálculo de PAT Latido a Latido y Análisis de Concordancia ---
    ecg_filt = filtfilt(sos_ecg, g_ecg, ecg_sin_dc);

    % 1) Realce de energía QRS (5 - 22 Hz + derivada al cuadrado) inmune a ondas T
    [z_qrs, p_qrs, k_qrs] = butter(3, [5 22] / (fs/2), 'bandpass');
    [sos_qrs, g_qrs]      = zp2sos(z_qrs, p_qrs, k_qrs);
    ecg_qrs               = filtfilt(sos_qrs, g_qrs, ecg_sin_dc);

    energia_qrs = movmean([0; diff(ecg_qrs)].^2, round(0.06 * fs));

    % Umbral robusto basado en la mediana de máximos locales cada 2 s (inmune a artefactos)
    n_bloques  = floor(length(energia_qrs) / (2 * fs));
    max_bloque = max(reshape(energia_qrs(1:n_bloques*2*fs), 2*fs, n_bloques), [], 1);
    umbral_qrs = 0.30 * median(max_bloque);

    [~, locs_qrs] = findpeaks(energia_qrs, ...
        'MinPeakDistance', round(0.42 * fs), ...
        'MinPeakHeight', umbral_qrs);

    % Determinar polaridad dominante del pico R una sola vez por registro (evita saltos al valle S)
    sgn_R = 1;
    if abs(prctile(ecg_filt, 0.5)) > abs(prctile(ecg_filt, 99.5))
        sgn_R = -1;
    end

    % Refinar cada detección al pico R exacto en ecg_filt (+/- 45 ms)
    locs_R = nan(size(locs_qrs));
    radio_r = round(0.045 * fs);
    for m = 1:length(locs_qrs)
        i1 = max(1, locs_qrs(m) - radio_r);
        i2 = min(length(ecg_filt), locs_qrs(m) + radio_r);
        [~, idx_local] = max(sgn_R * ecg_filt(i1:i2));
        locs_R(m) = i1 + idx_local - 1;
    end
    locs_R = unique(locs_R);

    PAT_Biopac    = [];
    PAT_MAX_crudo = [];
    t_R_validos   = [];
    t_pie_bio_vec = [];
    t_pie_max_vec = [];

    % Búsqueda del pie de onda (máximo de dPPG/dt) entre 100 ms y 450 ms tras cada R
    win_min = round(0.10 * fs);
    win_max = round(0.45 * fs);

    for n = 1:length(locs_R)
        idx_R = locs_R(n);
        if (idx_R + win_max) <= length(t_sync)
            rango = (idx_R + win_min) : (idx_R + win_max);

            [~, pos_bio] = max(dPPG_Biopac(rango));
            [~, pos_max] = max(dPPG_MAX(rango));

            t_R_n       = t_sync(idx_R);
            t_pie_bio_n = t_sync(rango(pos_bio));
            t_pie_max_n = t_sync(rango(pos_max));

            t_R_validos(end+1, 1)   = t_R_n;
            t_pie_bio_vec(end+1, 1) = t_pie_bio_n;
            t_pie_max_vec(end+1, 1) = t_pie_max_n;

            PAT_Biopac(end+1, 1)    = t_pie_bio_n - t_R_n;
            PAT_MAX_crudo(end+1, 1) = t_pie_max_n - t_R_n;
        end
    end

    % Compensación metrológica: PAT_MAX,comp[n] = PAT_MAX,crudo[n] - tau_latencia
    PAT_MAX_comp  = PAT_MAX_crudo - tau_latencia;

    % Errores temporales latido a latido pre y post compensación
    dPAT_crudo = PAT_MAX_crudo - PAT_Biopac;
    dPAT_comp  = PAT_MAX_comp  - PAT_Biopac;

    fprintf('--- Concordancia de PAT (%d latidos válidos) ---\n', length(PAT_Biopac));
    fprintf('PAT Biopac (Ref)        : %.2f +/- %.2f ms\n', mean(PAT_Biopac)*1000,    std(PAT_Biopac)*1000);
    fprintf('PAT MAX30102 Crudo      : %.2f +/- %.2f ms\n', mean(PAT_MAX_crudo)*1000, std(PAT_MAX_crudo)*1000);
    fprintf('PAT MAX30102 Compensado : %.2f +/- %.2f ms\n', mean(PAT_MAX_comp)*1000,  std(PAT_MAX_comp)*1000);
    fprintf('Error dPAT Crudo        : %.2f +/- %.2f ms\n', mean(dPAT_crudo)*1000,    std(dPAT_crudo)*1000);
    fprintf('Error dPAT Compensado   : %.2f +/- %.2f ms\n', mean(dPAT_comp)*1000,     std(dPAT_comp)*1000);

    %% --- H. Guardar Resultados para Comparación Final ---
    resumen(r).Registro            = string(tag);
    resumen(r).SNR_ECG_dB          = round(SNR_ecg_dB, 2);
    resumen(r).SNR_PPG_Bio_dB      = round(SNR_ppg_bio_dB, 2);
    resumen(r).SNR_PPG_MAX_dB      = round(SNR_ppg_max_dB, 2);
    resumen(r).Corr_Cruzada        = round(mean(corr_max_k, 'omitnan'), 3);
    resumen(r).Tau_Latencia_ms     = round(tau_latencia * 1000, 2);
    resumen(r).Jitter_Sigma_ms     = round(sigma_tau * 1000, 2);
    resumen(r).PAT_Bio_Media_ms    = round(mean(PAT_Biopac) * 1000, 2);
    resumen(r).PAT_Bio_DE_ms       = round(std(PAT_Biopac) * 1000, 2);
    resumen(r).PAT_MAX_Crudo_ms    = round(mean(PAT_MAX_crudo) * 1000, 2);
    resumen(r).PAT_MAX_Crudo_DE_ms = round(std(PAT_MAX_crudo) * 1000, 2);
    resumen(r).PAT_MAX_Comp_ms     = round(mean(PAT_MAX_comp) * 1000, 2);
    resumen(r).PAT_MAX_Comp_DE_ms  = round(std(PAT_MAX_comp) * 1000, 2);
    resumen(r).Error_Crudo_ms      = round(mean(dPAT_crudo) * 1000, 2);
    resumen(r).Error_Crudo_DE_ms   = round(std(dPAT_crudo) * 1000, 2);
    resumen(r).Error_Comp_ms       = round(mean(dPAT_comp) * 1000, 2);
    resumen(r).Error_Comp_DE_ms    = round(std(dPAT_comp) * 1000, 2);

    %% --- I. Gráficas de Verificación por Registro ---
    % Figura 1: Densidad Espectral de Potencia (PSD Welch)
    figure('Name', sprintf('PSD Welch - %s', tag), 'Color', 'w');
    subplot(3,1,1);
    plot(f, 10*log10(Pxx_ecg), 'k'); xlim([0 100]); grid on;
    title(sprintf('%s - PSD ECG Biopac (SNR = %.2f dB)', tag, SNR_ecg_dB));
    ylabel('PSD (dB/Hz)');

    subplot(3,1,2);
    plot(f, 10*log10(Pxx_ppg_bio), 'b'); xlim([0 40]); grid on;
    title(sprintf('%s - PSD PPG Biopac SS4LA (SNR = %.2f dB)', tag, SNR_ppg_bio_dB));
    ylabel('PSD (dB/Hz)');

    subplot(3,1,3);
    plot(f, 10*log10(Pxx_ppg_max), 'r'); xlim([0 40]); grid on;
    title(sprintf('%s - PSD PPG MAX30102 IR (SNR = %.2f dB)', tag, SNR_ppg_max_dB));
    ylabel('PSD (dB/Hz)'); xlabel('Frecuencia (Hz)');

    % Figura 2: Alineación Temporal, Derivadas y Detección de Puntos Fiduciales (zoom 10-20 s)
    idx_zoom = (t_sync >= 10) & (t_sync <= 20);
    ppg_bio_plot = ppg_bio_filt / max(abs(ppg_bio_filt(idx_zoom)));
    ppg_max_plot = ppg_max_filt / max(abs(ppg_max_filt(idx_zoom)));

    figure('Name', sprintf('Señales y Puntos Fiduciales - %s', tag), 'Color', 'w');
    subplot(3,1,1);
    plot(t_sync, ecg_filt, 'k'); hold on;
    plot(t_R_validos, ecg_filt(locs_R(1:length(t_R_validos))), 'ro', 'MarkerSize', 5);
    xlim([10 20]); grid on; ylabel('ECG (mV)');
    title(sprintf('%s - ECG y Picos R (Zoom 10-20 s)', tag));

    subplot(3,1,2);
    plot(t_sync, ppg_bio_plot, 'b', 'LineWidth', 1.1); hold on;
    plot(t_sync, ppg_max_plot, 'r--', 'LineWidth', 1.1);
    xlim([10 20]); grid on; ylabel('PPG Norm.');
    legend('Biopac SS4LA (Ref)', 'MAX30102 IR (Filtrado)');
    title('Ondas PPG Filtradas (0.5 - 15 Hz, SOS Fase Cero)');

    subplot(3,1,3);
    plot(t_sync, dPPG_Biopac, 'b'); hold on;
    plot(t_sync, dPPG_MAX, 'r--');
    plot(t_pie_bio_vec, interp1(t_sync, dPPG_Biopac, t_pie_bio_vec), 'bo', 'MarkerSize', 5);
    plot(t_pie_max_vec, interp1(t_sync, dPPG_MAX,    t_pie_max_vec), 'rx', 'MarkerSize', 6);
    xlim([10 20]); grid on; ylabel('dPPG/dt Norm.'); xlabel('Tiempo (s)');
    title(sprintf('Primera Derivada y Pie de Onda (\\tau = %.2f ms, \\sigma_\\tau = %.2f ms)', ...
          tau_latencia*1000, sigma_tau*1000));

    % Figura 3: Evolución Latido a Latido del PAT (Crudo vs. Compensado)
    figure('Name', sprintf('Concordancia PAT - %s', tag), 'Color', 'w');
    plot(t_R_validos, PAT_Biopac * 1000,    'b-o', 'MarkerSize', 4); hold on;
    plot(t_R_validos, PAT_MAX_crudo * 1000, 'r--s', 'MarkerSize', 4);
    plot(t_R_validos, PAT_MAX_comp * 1000,  'g-^', 'MarkerSize', 4, 'LineWidth', 1.2);
    grid on; xlabel('Tiempo (s)'); ylabel('PAT (ms)');
    legend('PAT Biopac (Referencia)', 'PAT MAX30102 Crudo', 'PAT MAX30102 Compensado');
    title(sprintf('%s - Comparativa PAT Latido a Latido (Error residual: %.2f +/- %.2f ms)', ...
          tag, mean(dPAT_comp)*1000, std(dPAT_comp)*1000));
end

%% 3. Tabla Comparativa Final en Formato Vertical: REG1 vs. REG2
fprintf('\n====================================================================\n');
fprintf(' TABLA RESUMEN COMPARATIVA (FORMATO VERTICAL): REG1 vs. REG2\n');
fprintf('====================================================================\n');

T_hor        = struct2table(resumen);
nombres_vars = T_hor.Properties.VariableNames(2:end)';   % Nombres de las métricas en filas
datos_mat    = table2array(T_hor(:, 2:end))';            % Transpone valores (Métricas x Registros)

tabla_vertical = array2table(datos_mat, ...
    'RowNames', nombres_vars, ...
    'VariableNames', cellstr(T_hor.Registro));

disp(tabla_vertical);

writetable(tabla_vertical, 'Resumen_Sujeto03.xlsx', 'WriteRowNames', true);
