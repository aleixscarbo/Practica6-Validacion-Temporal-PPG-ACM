%% ========================================================================
%  PRÁCTICA 6: Procesamiento en Lote (N = 6 Voluntarios) - Versión 2
%  Caracterización Metrológica de Latencia Digital y Concordancia Temporal
%  en Fotopletismografía (MAX30102 vs. Biopac SS4LA)
%  ========================================================================
%  Mejoras en v2:
%    - Ventana de búsqueda en xcorr ampliada a +/- 90 ms (evita truncamiento)
%    - Tope de búsqueda de pie de onda acotado al ciclo RR actual (sin
%      descartar ningún latido ni invadir el latido siguiente)
%    - Figuras optimizadas para formato artículo IEEE (300 dpi, sin etiquetas
%      encimadas y recuadros estadísticos limpios en Bland-Altman)
%
%  Requisitos de carpeta:
%    - Bitacora_Sujetos.csv en la carpeta actual (o dentro de SUJETOS/)
%    - Subcarpetas: SUJETOS/P1_ACM_SUJ01 ... SUJETOS/P1_ACM_SUJ06
%      conteniendo: P1_ACM_SUJ0Y_REG1.txt, P1_ACM_SUJ0Y_REG1.csv,
%                   P1_ACM_SUJ0Y_REG2.txt, P1_ACM_SUJ0Y_REG2.csv
%  Salidas generadas:
%    - Resultados_Grupo_Practica6_v2.xlsx (5 hojas consolidadas)
%    - Resumen_Consolidado_P6_v2.csv      (tabla plana de los 12 registros)
%    - Datos_Procesados_P6_v2.mat         (vectores y estructuras procesadas)
%    - Figuras_IEEE/*.png                 (5 figuras a 300 dpi para IEEE)
%  ========================================================================
clear; clc; close all;

%% 1. Configuración Global y Localización de Archivos
fs              = 1000;                  % Frecuencia objetivo uniforme (Hz)
auto_polaridad  = true;                  % Alinea polaridad MAX30102 vs Biopac
lim_lag_s       = 0.09;                  % Búsqueda bidireccional xcorr (+/- 90 ms)
carpeta_sujetos = 'SUJETOS';             % Carpeta raíz con subcarpetas por sujeto
carpeta_figuras = 'Figuras_IEEE';        % Carpeta de salida para figuras (300 dpi)
archivo_excel   = 'Resultados_Grupo_Practica6_v2.xlsx';
archivo_csv_out = 'Resumen_Consolidado_P6_v2.csv';
archivo_mat_out = 'Datos_Procesados_P6_v2.mat';

% Sujeto y registro usados para las gráficas de señales detalladas (Fig. 3 y Fig. 4A)
sujeto_ejemplo  = 'P1_ACM_SUJ01';
reg_ejemplo     = 'REG1';

% Localizar Bitacora_Sujetos.csv
if isfile('Bitacora_Sujetos.csv')
    ruta_bitacora = 'Bitacora_Sujetos.csv';
elseif isfile(fullfile(carpeta_sujetos, 'Bitacora_Sujetos.csv'))
    ruta_bitacora = fullfile(carpeta_sujetos, 'Bitacora_Sujetos.csv');
else
    error('No se encontró Bitacora_Sujetos.csv en la carpeta actual ni en "%s".', carpeta_sujetos);
end

if ~isfolder(carpeta_figuras)
    mkdir(carpeta_figuras);
end

bitacora  = readtable(ruta_bitacora, 'TextType', 'string');
n_sujetos = height(bitacora);
registros = ["REG1", "REG2"];

fprintf('========================================================================\n');
fprintf(' INICIO DE PROCESAMIENTO EN LOTE (v2) | Bitácora: %s (%d sujetos)\n', ruta_bitacora, n_sujetos);
fprintf(' Ventana xcorr: +/- %.0f ms | Retención de latidos: 100%% (sin descarte)\n', lim_lag_s*1000);
fprintf('========================================================================\n');

%% 2. Parámetros de Welch y Diseño de Filtros en Secciones de Segundo Orden (SOS)
% PSD de Welch: Ventanas Hanning de 4 s, 50% traslape, fs = 1000 Hz
duracion_ventana_s = 4;
N_ventana          = duracion_ventana_s * fs;   % 4000 muestras
N_traslape         = N_ventana / 2;             % 2000 muestras (50%)
N_fft              = N_ventana;                 % 4000 puntos FFT
ventana_hann       = hanning(N_ventana);

% 1) Filtro pasa-banda Butterworth 4.º orden (0.5 - 15 Hz) para PPG (fase cero)
[z_ppg, p_ppg, k_ppg] = butter(4, [0.5 15] / (fs/2), 'bandpass');
[sos_ppg, g_ppg]      = zp2sos(z_ppg, p_ppg, k_ppg);

% 2) Filtro pasa-banda Butterworth 4.º orden (0.5 - 35 Hz) para ECG
[z_ecg, p_ecg, k_ecg] = butter(4, [0.5 35] / (fs/2), 'bandpass');
[sos_ecg, g_ecg]      = zp2sos(z_ecg, p_ecg, k_ecg);

% 3) Filtro pasa-banda Butterworth 3.º orden (5 - 22 Hz) para energía QRS
[z_qrs, p_qrs, k_qrs] = butter(3, [5 22] / (fs/2), 'bandpass');
[sos_qrs, g_qrs]      = zp2sos(z_qrs, p_qrs, k_qrs);

%% 3. PASADA 1: Procesamiento Individual de los 12 Registros (N = 6 x 2)
res       = struct();
datos_lat = cell(n_sujetos * 2, 1);    % Vectores latido a latido para Pasada 2
ejemplo   = struct();                  % Señales del sujeto representativo
idx_reg   = 0;

for s = 1:n_sujetos
    id_suj  = strtrim(bitacora.ID_Sujeto(s));
    sexo    = strtrim(bitacora.Sexo(s));
    edad    = bitacora.Edad(s);
    brazo   = bitacora.Longitud_Brazo_cm(s);
    i_led   = bitacora.Corriente_LED_mA(s);
    dir_suj = fullfile(carpeta_sujetos, id_suj);

    for r = 1:numel(registros)
        idx_reg     = idx_reg + 1;
        tag         = registros(r);
        archivo_txt = fullfile(dir_suj, sprintf('%s_%s.txt', id_suj, tag));
        archivo_csv = fullfile(dir_suj, sprintf('%s_%s.csv', id_suj, tag));

        fprintf('\n[%02d/%02d] Procesando %s - %s ...\n', idx_reg, n_sujetos*2, id_suj, tag);

        if ~isfile(archivo_txt) || ~isfile(archivo_csv)
            error('Falta "%s" o "%s". Verifica la estructura SUJETOS/%s/.', archivo_txt, archivo_csv, id_suj);
        end

        %% --- A. Lectura de Datos Crudos ---
        datos_bio = rmmissing(readmatrix(archivo_txt));
        if size(datos_bio, 2) < 4
            datos_bio = rmmissing(readmatrix(archivo_txt, 'NumHeaderLines', 13));
        end
        datos_max = readtable(archivo_csv);

        % Detectar si columna 1 de Biopac está en minutos o en segundos
        if median(diff(datos_bio(:, 1))) < 1e-4
            t_bio = datos_bio(:, 1) * 60;
        else
            t_bio = datos_bio(:, 1);
        end
        ecg_bio  = datos_bio(:, 2);    % CH1: ECG [mV]
        ppg_bio  = datos_bio(:, 3);    % CH2: PPG SS4LA [mV]
        trig_bio = datos_bio(:, 4);    % CH3: Trigger [mV]

        %% --- B. Detección Automática de Flancos del Trigger y Recorte ---
        % 1) Biopac (.txt)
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

        % 2) MAX30102 (.csv)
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

        [t_max_rec, idx_unicos] = unique(t_max_rec, 'stable');
        ppg_ir_rec = ppg_ir_rec(idx_unicos);

        pct_rango = 100 * mean(ppg_ir_rec) / 262144;   % % del rango dinámico de 18 bits

        %% --- C. Alineación y Remuestreo Cúbico (Spline) a 1000 Hz ---
        duracion_comun = min(t_bio_rec(end), t_max_rec(end));
        t_sync         = (0 : 1/fs : duracion_comun)';

        ecg_sync     = interp1(t_bio_rec, ecg_bio_rec, t_sync, 'linear');
        ppg_bio_sync = interp1(t_bio_rec, ppg_bio_rec, t_sync, 'linear');
        ppg_max_sync = interp1(t_max_rec, ppg_ir_rec,  t_sync, 'spline');

        %% --- D. Control de Calidad de Señal (SNR por PSD de Welch) ---
        ecg_sin_dc     = detrend(ecg_sync);
        ppg_bio_sin_dc = detrend(ppg_bio_sync);
        ppg_max_sin_dc = detrend(ppg_max_sync);

        [Pxx_ecg, f]     = pwelch(ecg_sin_dc,     ventana_hann, N_traslape, N_fft, fs);
        [Pxx_ppg_bio, ~] = pwelch(ppg_bio_sin_dc, ventana_hann, N_traslape, N_fft, fs);
        [Pxx_ppg_max, ~] = pwelch(ppg_max_sin_dc, ventana_hann, N_traslape, N_fft, fs);

        % Bandas ECG: señal [0.5 - 35 Hz], ruido [40 - 100 Hz]
        P_sig_ecg  = bandpower(Pxx_ecg, f, [0.5 35],  'psd');
        P_noi_ecg  = bandpower(Pxx_ecg, f, [40 100],  'psd');
        P_60hz_ecg = bandpower(Pxx_ecg, f, [59 61],   'psd');
        SNR_ecg_dB = 10 * log10(P_sig_ecg / P_noi_ecg);
        pct_60hz   = 100 * P_60hz_ecg / P_sig_ecg;

        % Bandas PPG: señal [0.5 - 12 Hz], ruido [15 - 35 Hz]
        P_sig_bio      = bandpower(Pxx_ppg_bio, f, [0.5 12], 'psd');
        P_noi_bio      = bandpower(Pxx_ppg_bio, f, [15 35],  'psd');
        SNR_ppg_bio_dB = 10 * log10(P_sig_bio / P_noi_bio);

        P_sig_max      = bandpower(Pxx_ppg_max, f, [0.5 12], 'psd');
        P_noi_max      = bandpower(Pxx_ppg_max, f, [15 35],  'psd');
        SNR_ppg_max_dB = 10 * log10(P_sig_max / P_noi_max);

        if (SNR_ppg_bio_dB < 12) || (SNR_ppg_max_dB < 12)
            estado_snr = "RECHAZADO";
            warning('%s-%s RECHAZADO: SNR PPG < 12 dB (Bio=%.2f dB, MAX=%.2f dB).', ...
                    id_suj, tag, SNR_ppg_bio_dB, SNR_ppg_max_dB);
        else
            estado_snr = "ACEPTADO";
        end

        %% --- E. Acondicionamiento de Fase Cero (SOS + filtfilt) y dPPG/dt ---
        ppg_bio_filt = filtfilt(sos_ppg, g_ppg, ppg_bio_sin_dc);
        ppg_max_filt = filtfilt(sos_ppg, g_ppg, ppg_max_sin_dc);

        polaridad_txt = "Directa";
        if auto_polaridad
            idx_est    = (t_sync >= 2) & (t_sync <= duracion_comun - 2);
            [r_pos, ~] = xcorr(ppg_max_filt(idx_est),  ppg_bio_filt(idx_est), round(0.10 * fs), 'normalized');
            [r_neg, ~] = xcorr(-ppg_max_filt(idx_est), ppg_bio_filt(idx_est), round(0.10 * fs), 'normalized');
            if max(r_neg) > max(r_pos)
                ppg_max_filt  = -ppg_max_filt;
                polaridad_txt = "Invertida";
            end
        end

        dPPG_bio_raw = gradient(ppg_bio_filt, 1/fs);
        dPPG_max_raw = gradient(ppg_max_filt, 1/fs);

        escala_d_bio = prctile(abs(dPPG_bio_raw(t_sync >= 1 & t_sync <= duracion_comun - 1)), 99.5);
        escala_d_max = prctile(abs(dPPG_max_raw(t_sync >= 1 & t_sync <= duracion_comun - 1)), 99.5);

        dPPG_Biopac  = dPPG_bio_raw / escala_d_bio;
        dPPG_MAX     = dPPG_max_raw / escala_d_max;

        %% --- F. Latencia (tau) y Jitter (sigma_tau) en 12 Ventanas de 10 s ---
        N_win_10s    = 10 * fs;
        num_ventanas = min(12, floor((length(t_sync) + 10) / N_win_10s));
        tau_k        = nan(num_ventanas, 1);
        corr_max_k   = nan(num_ventanas, 1);

        for k = 1:num_ventanas
            idx_ini = (k - 1) * N_win_10s + 1;
            idx_fin = min(k * N_win_10s, length(t_sync));

            [R_xy, lags] = xcorr(dPPG_MAX(idx_ini:idx_fin), dPPG_Biopac(idx_ini:idx_fin), 'normalized');

            mascara_lag = (lags >= -round(lim_lag_s * fs)) & (lags <= round(lim_lag_s * fs));
            R_sub       = R_xy(mascara_lag);
            lags_sub    = lags(mascara_lag);

            [corr_max_k(k), idx_pico] = max(R_sub);
            tau_k(k)                  = lags_sub(idx_pico) / fs;
        end

        tau_latencia  = mean(tau_k, 'omitnan');
        sigma_tau     = std(tau_k, 'omitnan');
        corr_media    = mean(corr_max_k, 'omitnan');
        n_tope_lim    = sum(abs(tau_k) >= (lim_lag_s - 0.001));
        alerta_limite = "OK";
        if n_tope_lim > 0
            alerta_limite = sprintf("REVISAR (%d/%d vent.)", n_tope_lim, num_ventanas);
            warning('%s-%s: %d ventana(s) tocaron el límite de +/-%.0f ms.', ...
                    id_suj, tag, n_tope_lim, lim_lag_s*1000);
        end

        %% --- G. Cálculo de PAT Latido a Latido (100% Latidos, Acotado al Ciclo RR) ---
        ecg_filt    = filtfilt(sos_ecg, g_ecg, ecg_sin_dc);
        ecg_qrs     = filtfilt(sos_qrs, g_qrs, ecg_sin_dc);
        energia_qrs = movmean([0; diff(ecg_qrs)].^2, round(0.06 * fs));

        n_bloques  = floor(length(energia_qrs) / (2 * fs));
        max_bloque = max(reshape(energia_qrs(1:n_bloques*2*fs), 2*fs, n_bloques), [], 1);
        umbral_qrs = 0.30 * median(max_bloque);

        [~, locs_qrs] = findpeaks(energia_qrs, ...
            'MinPeakDistance', round(0.42 * fs), ...
            'MinPeakHeight', umbral_qrs);

        % Polaridad dominante del complejo QRS fija por registro (evita saltos al valle S)
        sgn_R = 1;
        if abs(prctile(ecg_filt, 0.5)) > abs(prctile(ecg_filt, 99.5))
            sgn_R = -1;
        end

        locs_R  = nan(size(locs_qrs));
        radio_r = round(0.045 * fs);
        for m = 1:length(locs_qrs)
            i1 = max(1, locs_qrs(m) - radio_r);
            i2 = min(length(ecg_filt), locs_qrs(m) + radio_r);
            [~, idx_local] = max(sgn_R * ecg_filt(i1:i2));
            locs_R(m) = i1 + idx_local - 1;
        end
        locs_R = unique(locs_R);

        win_min       = round(0.10 * fs);
        win_max       = round(0.45 * fs);
        margen_rr     = round(0.05 * fs);   % Evita invadir el complejo QRS del latido siguiente
        PAT_Biopac    = [];
        PAT_MAX_crudo = [];
        t_R_validos   = [];
        idx_R_validos = [];
        t_pie_bio_vec = [];
        t_pie_max_vec = [];

        for n = 1:length(locs_R)
            idx_R = locs_R(n);
            if (idx_R + win_max) <= length(t_sync)
                if n < length(locs_R)
                    lim_sup_ciclo = locs_R(n + 1) - margen_rr;
                else
                    lim_sup_ciclo = length(t_sync);
                end
                idx_ini_b = idx_R + win_min;
                idx_fin_b = min(idx_R + win_max, lim_sup_ciclo);

                if idx_fin_b > idx_ini_b
                    rango = idx_ini_b : idx_fin_b;
                    [~, pos_bio] = max(dPPG_Biopac(rango));
                    [~, pos_max] = max(dPPG_MAX(rango));

                    t_R_n       = t_sync(idx_R);
                    t_pie_bio_n = t_sync(rango(pos_bio));
                    t_pie_max_n = t_sync(rango(pos_max));

                    t_R_validos(end+1, 1)   = t_R_n;
                    idx_R_validos(end+1, 1) = idx_R;
                    t_pie_bio_vec(end+1, 1) = t_pie_bio_n;
                    t_pie_max_vec(end+1, 1) = t_pie_max_n;

                    PAT_Biopac(end+1, 1)    = t_pie_bio_n - t_R_n;
                    PAT_MAX_crudo(end+1, 1) = t_pie_max_n - t_R_n;
                end
            end
        end

        % Compensación individual por registro
        PAT_MAX_comp_ind = PAT_MAX_crudo - tau_latencia;
        dPAT_crudo       = PAT_MAX_crudo    - PAT_Biopac;
        dPAT_comp_ind    = PAT_MAX_comp_ind - PAT_Biopac;

        fprintf('   SNR(ECG/Bio/MAX): %.1f / %.1f / %.1f dB [%s] | DC=%.1f%%\n', ...
                SNR_ecg_dB, SNR_ppg_bio_dB, SNR_ppg_max_dB, estado_snr, pct_rango);
        fprintf('   tau = %+.2f +/- %.2f ms (rango [%.1f, %.1f] ms, R=%.3f, %s)\n', ...
                tau_latencia*1000, sigma_tau*1000, min(tau_k)*1000, max(tau_k)*1000, corr_media, alerta_limite);
        fprintf('   Latidos=%d | dPAT crudo=%+.2f +/- %.2f ms -> comp(ind)=%+.2f +/- %.2f ms\n', ...
                length(PAT_Biopac), mean(dPAT_crudo)*1000, std(dPAT_crudo)*1000, ...
                mean(dPAT_comp_ind)*1000, std(dPAT_comp_ind)*1000);

        %% --- H. Almacenar Resultados de Pasada 1 ---
        res(idx_reg).ID_Sujeto              = id_suj;
        res(idx_reg).Registro               = tag;
        res(idx_reg).Sexo                   = sexo;
        res(idx_reg).Edad                   = edad;
        res(idx_reg).Longitud_Brazo_cm      = brazo;
        res(idx_reg).Corriente_LED_mA       = i_led;
        res(idx_reg).Duracion_s             = round(duracion_comun, 2);
        res(idx_reg).Nivel_DC_pct           = round(pct_rango, 1);
        res(idx_reg).SNR_ECG_dB             = round(SNR_ecg_dB, 2);
        res(idx_reg).Pot_60Hz_pct           = round(pct_60hz, 3);
        res(idx_reg).SNR_PPG_Bio_dB         = round(SNR_ppg_bio_dB, 2);
        res(idx_reg).SNR_PPG_MAX_dB         = round(SNR_ppg_max_dB, 2);
        res(idx_reg).Estado_SNR             = estado_snr;
        res(idx_reg).Polaridad_MAX          = polaridad_txt;
        res(idx_reg).Ventanas_10s           = num_ventanas;
        res(idx_reg).Corr_Cruzada           = round(corr_media, 3);
        res(idx_reg).Tau_Latencia_ms        = round(tau_latencia * 1000, 2);
        res(idx_reg).Jitter_Sigma_ms        = round(sigma_tau * 1000, 2);
        res(idx_reg).Tau_Min_ms             = round(min(tau_k) * 1000, 2);
        res(idx_reg).Tau_Max_ms             = round(max(tau_k) * 1000, 2);
        res(idx_reg).Alerta_Limite_90ms     = alerta_limite;
        res(idx_reg).N_Latidos              = length(PAT_Biopac);
        res(idx_reg).PAT_Bio_Media_ms       = round(mean(PAT_Biopac) * 1000, 2);
        res(idx_reg).PAT_Bio_DE_ms          = round(std(PAT_Biopac) * 1000, 2);
        res(idx_reg).PAT_MAX_Crudo_ms       = round(mean(PAT_MAX_crudo) * 1000, 2);
        res(idx_reg).PAT_MAX_Crudo_DE_ms    = round(std(PAT_MAX_crudo) * 1000, 2);
        res(idx_reg).PAT_MAX_Comp_Ind_ms    = round(mean(PAT_MAX_comp_ind) * 1000, 2);
        res(idx_reg).PAT_MAX_Comp_Ind_DE_ms = round(std(PAT_MAX_comp_ind) * 1000, 2);
        res(idx_reg).Error_Crudo_ms         = round(mean(dPAT_crudo) * 1000, 2);
        res(idx_reg).Error_Crudo_DE_ms      = round(std(dPAT_crudo) * 1000, 2);
        res(idx_reg).Error_Comp_Ind_ms      = round(mean(dPAT_comp_ind) * 1000, 2);
        res(idx_reg).Error_Comp_Ind_DE_ms   = round(std(dPAT_comp_ind) * 1000, 2);

        % Guardar vectores completos para Pasada 2
        datos_lat{idx_reg} = struct( ...
            'ID_Sujeto',     id_suj, ...
            'Registro',      tag, ...
            'tau_k_s',       tau_k, ...
            'tau_ind_s',     tau_latencia, ...
            't_R',           t_R_validos, ...
            'PAT_Bio',       PAT_Biopac, ...
            'PAT_MAX_crudo', PAT_MAX_crudo, ...
            'PAT_MAX_ind',   PAT_MAX_comp_ind, ...
            'dPAT_crudo',    dPAT_crudo, ...
            'dPAT_ind',      dPAT_comp_ind ...
        );

        % Guardar señales del registro representativo para Fig. 3 y Fig. 4A
        if (id_suj == string(sujeto_ejemplo)) && (tag == string(reg_ejemplo))
            ejemplo.ID_Sujeto     = id_suj;
            ejemplo.Registro      = tag;
            ejemplo.t_sync        = t_sync;
            ejemplo.ecg_filt      = ecg_filt;
            ejemplo.ppg_bio_filt  = ppg_bio_filt;
            ejemplo.ppg_max_filt  = ppg_max_filt;
            ejemplo.dPPG_Biopac   = dPPG_Biopac;
            ejemplo.dPPG_MAX      = dPPG_MAX;
            ejemplo.t_R_validos   = t_R_validos;
            ejemplo.idx_R_validos = idx_R_validos;
            ejemplo.t_pie_bio_vec = t_pie_bio_vec;
            ejemplo.t_pie_max_vec = t_pie_max_vec;
            ejemplo.tau_ind_s     = tau_latencia;
            ejemplo.sigma_tau_s   = sigma_tau;
            ejemplo.idx_res       = idx_reg;
        end
    end
end

%% 4. PASADA 2: Constante Global del Sensor (tau_global) y Concordancia Grupal
tau_todos_s   = cellfun(@(d) d.tau_ind_s, datos_lat);
tau_global_s  = mean(tau_todos_s);               % Media de los 12 registros (constante única)
sigma_glob_s  = std(tau_todos_s);                % Dispersión inter-registro de tau

all_tau_win_r1 = []; all_tau_win_r2 = [];
pool_bio_r1 = []; pool_crudo_r1 = []; pool_ind_r1 = []; pool_glob_r1 = [];
pool_bio_r2 = []; pool_crudo_r2 = []; pool_ind_r2 = []; pool_glob_r2 = [];

for i = 1:numel(datos_lat)
    d = datos_lat{i};

    % Compensación usando constante única global (tau_global)
    PAT_MAX_comp_glob = d.PAT_MAX_crudo - tau_global_s;
    dPAT_comp_glob    = PAT_MAX_comp_glob - d.PAT_Bio;

    datos_lat{i}.PAT_MAX_glob = PAT_MAX_comp_glob;
    datos_lat{i}.dPAT_glob    = dPAT_comp_glob;

    res(i).Tau_Global_Aplicado_ms  = round(tau_global_s * 1000, 2);
    res(i).PAT_MAX_Comp_Glob_ms    = round(mean(PAT_MAX_comp_glob) * 1000, 2);
    res(i).PAT_MAX_Comp_Glob_DE_ms = round(std(PAT_MAX_comp_glob) * 1000, 2);
    res(i).Error_Comp_Glob_ms      = round(mean(dPAT_comp_glob) * 1000, 2);
    res(i).Error_Comp_Glob_DE_ms   = round(std(dPAT_comp_glob) * 1000, 2);

    if d.Registro == "REG1"
        all_tau_win_r1 = [all_tau_win_r1; d.tau_k_s];
        pool_bio_r1    = [pool_bio_r1;    d.PAT_Bio];
        pool_crudo_r1  = [pool_crudo_r1;  d.PAT_MAX_crudo];
        pool_ind_r1    = [pool_ind_r1;    d.PAT_MAX_ind];
        pool_glob_r1   = [pool_glob_r1;   PAT_MAX_comp_glob];
    else
        all_tau_win_r2 = [all_tau_win_r2; d.tau_k_s];
        pool_bio_r2    = [pool_bio_r2;    d.PAT_Bio];
        pool_crudo_r2  = [pool_crudo_r2;  d.PAT_MAX_crudo];
        pool_ind_r2    = [pool_ind_r2;    d.PAT_MAX_ind];
        pool_glob_r2   = [pool_glob_r2;   PAT_MAX_comp_glob];
    end
end

T_full = struct2table(res);
idx_r1 = (T_full.Registro == "REG1");
idx_r2 = (T_full.Registro == "REG2");

%% 5. Construcción de Tablas Consolidadas (Hojas Excel + CSV)
% Hoja 1: Calidad de señal (SNR)
T_snr = T_full(:, {'ID_Sujeto','Registro','Sexo','Edad','Longitud_Brazo_cm', ...
                   'Corriente_LED_mA','Duracion_s','Nivel_DC_pct', ...
                   'SNR_ECG_dB','Pot_60Hz_pct','SNR_PPG_Bio_dB','SNR_PPG_MAX_dB','Estado_SNR'});

% Hoja 2: Latencia y Jitter
T_lat = T_full(:, {'ID_Sujeto','Registro','Polaridad_MAX','Ventanas_10s', ...
                   'Corr_Cruzada','Tau_Latencia_ms','Jitter_Sigma_ms', ...
                   'Tau_Min_ms','Tau_Max_ms','Alerta_Limite_90ms'});

% Hoja 3: Concordancia de PAT (Crudo vs Compensado Individual vs Compensado Global)
T_pat = T_full(:, {'ID_Sujeto','Registro','N_Latidos', ...
                   'PAT_Bio_Media_ms','PAT_Bio_DE_ms', ...
                   'PAT_MAX_Crudo_ms','PAT_MAX_Crudo_DE_ms', ...
                   'PAT_MAX_Comp_Ind_ms','PAT_MAX_Comp_Ind_DE_ms', ...
                   'Error_Crudo_ms','Error_Crudo_DE_ms', ...
                   'Error_Comp_Ind_ms','Error_Comp_Ind_DE_ms', ...
                   'Tau_Global_Aplicado_ms','PAT_MAX_Comp_Glob_ms','PAT_MAX_Comp_Glob_DE_ms', ...
                   'Error_Comp_Glob_ms','Error_Comp_Glob_DE_ms'});

% Hoja 5: Comparativa pareada REG1 vs REG2 (Efecto de intercambio anatómico)
T_r1 = T_full(idx_r1, :);
T_r2 = T_full(idx_r2, :);
T_swap = table( ...
    T_r1.ID_Sujeto, ...
    T_r1.Sexo, ...
    T_r1.Longitud_Brazo_cm, ...
    T_r1.Tau_Latencia_ms, ...
    T_r2.Tau_Latencia_ms, ...
    round((T_r1.Tau_Latencia_ms + T_r2.Tau_Latencia_ms)/2, 2), ...
    round(T_r1.Tau_Latencia_ms - T_r2.Tau_Latencia_ms, 2), ...
    T_r1.Jitter_Sigma_ms, ...
    T_r2.Jitter_Sigma_ms, ...
    T_r1.Error_Crudo_ms, ...
    T_r2.Error_Crudo_ms, ...
    T_r1.Error_Comp_Ind_ms, ...
    T_r2.Error_Comp_Ind_ms, ...
    T_r1.Error_Comp_Glob_ms, ...
    T_r2.Error_Comp_Glob_ms, ...
    'VariableNames', {'ID_Sujeto','Sexo','Longitud_Brazo_cm', ...
        'Tau_REG1_ms','Tau_REG2_ms','Tau_Promedio_Instr_ms','Delta_Swap_R1_R2_ms', ...
        'Jitter_REG1_ms','Jitter_REG2_ms', ...
        'Err_Crudo_R1_ms','Err_Crudo_R2_ms', ...
        'Err_CompInd_R1_ms','Err_CompInd_R2_ms', ...
        'Err_CompGlob_R1_ms','Err_CompGlob_R2_ms'} ...
);

% Hoja 4: Resumen Grupal (Inter-sujeto y Agregado Latido a Latido)
pool_bio_all   = [pool_bio_r1;   pool_bio_r2];
pool_crudo_all = [pool_crudo_r1; pool_crudo_r2];
pool_ind_all   = [pool_ind_r1;   pool_ind_r2];
pool_glob_all  = [pool_glob_r1;  pool_glob_r2];
all_tau_win    = [all_tau_win_r1; all_tau_win_r2];

d_crudo_r1  = (pool_crudo_r1  - pool_bio_r1)  * 1000;
d_ind_r1    = (pool_ind_r1    - pool_bio_r1)  * 1000;
d_glob_r1   = (pool_glob_r1   - pool_bio_r1)  * 1000;

d_crudo_r2  = (pool_crudo_r2  - pool_bio_r2)  * 1000;
d_ind_r2    = (pool_ind_r2    - pool_bio_r2)  * 1000;
d_glob_r2   = (pool_glob_r2   - pool_bio_r2)  * 1000;

d_crudo_all = (pool_crudo_all - pool_bio_all) * 1000;
d_ind_all   = (pool_ind_all   - pool_bio_all) * 1000;
d_glob_all  = (pool_glob_all  - pool_bio_all) * 1000;

Grupo_Etiqueta = [
    "REG1 Inter-sujeto (N=6)";
    "REG2 Inter-sujeto (N=6)";
    "Global Inter-registro (N=12)";
    "REG1 Latidos Pooled";
    "REG2 Latidos Pooled";
    "Global Latidos Pooled"
];

N_obs = [
    sum(idx_r1);
    sum(idx_r2);
    height(T_full);
    length(pool_bio_r1);
    length(pool_bio_r2);
    length(pool_bio_all)
];

Tau_Media_ms = round([
    mean(T_r1.Tau_Latencia_ms);
    mean(T_r2.Tau_Latencia_ms);
    mean(T_full.Tau_Latencia_ms);
    mean(all_tau_win_r1, 'omitnan') * 1000;
    mean(all_tau_win_r2, 'omitnan') * 1000;
    mean(all_tau_win, 'omitnan') * 1000
], 2);

Tau_DE_ms = round([
    std(T_r1.Tau_Latencia_ms);
    std(T_r2.Tau_Latencia_ms);
    std(T_full.Tau_Latencia_ms);
    std(all_tau_win_r1, 'omitnan') * 1000;
    std(all_tau_win_r2, 'omitnan') * 1000;
    std(all_tau_win, 'omitnan') * 1000
], 2);

Jitter_Media_ms = round([
    mean(T_r1.Jitter_Sigma_ms);
    mean(T_r2.Jitter_Sigma_ms);
    mean(T_full.Jitter_Sigma_ms);
    NaN; NaN; NaN
], 2);

PAT_Bio_Med_ms = round([
    mean(T_r1.PAT_Bio_Media_ms);
    mean(T_r2.PAT_Bio_Media_ms);
    mean(T_full.PAT_Bio_Media_ms);
    mean(pool_bio_r1) * 1000;
    mean(pool_bio_r2) * 1000;
    mean(pool_bio_all) * 1000
], 2);

PAT_Bio_DE_ms = round([
    std(T_r1.PAT_Bio_Media_ms);
    std(T_r2.PAT_Bio_Media_ms);
    std(T_full.PAT_Bio_Media_ms);
    std(pool_bio_r1) * 1000;
    std(pool_bio_r2) * 1000;
    std(pool_bio_all) * 1000
], 2);

Err_Crudo_Med_ms = round([
    mean(T_r1.Error_Crudo_ms);
    mean(T_r2.Error_Crudo_ms);
    mean(T_full.Error_Crudo_ms);
    mean(d_crudo_r1);
    mean(d_crudo_r2);
    mean(d_crudo_all)
], 2);

Err_Crudo_DE_ms = round([
    std(T_r1.Error_Crudo_ms);
    std(T_r2.Error_Crudo_ms);
    std(T_full.Error_Crudo_ms);
    std(d_crudo_r1);
    std(d_crudo_r2);
    std(d_crudo_all)
], 2);

Err_CompInd_Med_ms = round([
    mean(T_r1.Error_Comp_Ind_ms);
    mean(T_r2.Error_Comp_Ind_ms);
    mean(T_full.Error_Comp_Ind_ms);
    mean(d_ind_r1);
    mean(d_ind_r2);
    mean(d_ind_all)
], 2);

Err_CompInd_DE_ms = round([
    std(T_r1.Error_Comp_Ind_ms);
    std(T_r2.Error_Comp_Ind_ms);
    std(T_full.Error_Comp_Ind_ms);
    std(d_ind_r1);
    std(d_ind_r2);
    std(d_ind_all)
], 2);

Err_CompGlob_Med_ms = round([
    mean(T_r1.Error_Comp_Glob_ms);
    mean(T_r2.Error_Comp_Glob_ms);
    mean(T_full.Error_Comp_Glob_ms);
    mean(d_glob_r1);
    mean(d_glob_r2);
    mean(d_glob_all)
], 2);

Err_CompGlob_DE_ms = round([
    std(T_r1.Error_Comp_Glob_ms);
    std(T_r2.Error_Comp_Glob_ms);
    std(T_full.Error_Comp_Glob_ms);
    std(d_glob_r1);
    std(d_glob_r2);
    std(d_glob_all)
], 2);

MAE_Crudo_ms    = round([mean(abs(T_r1.Error_Crudo_ms));     mean(abs(T_r2.Error_Crudo_ms));     mean(abs(T_full.Error_Crudo_ms));     mean(abs(d_crudo_r1)); mean(abs(d_crudo_r2)); mean(abs(d_crudo_all))], 2);
MAE_CompInd_ms  = round([mean(abs(T_r1.Error_Comp_Ind_ms));  mean(abs(T_r2.Error_Comp_Ind_ms));  mean(abs(T_full.Error_Comp_Ind_ms));  mean(abs(d_ind_r1));   mean(abs(d_ind_r2));   mean(abs(d_ind_all))],   2);
MAE_CompGlob_ms = round([mean(abs(T_r1.Error_Comp_Glob_ms)); mean(abs(T_r2.Error_Comp_Glob_ms)); mean(abs(T_full.Error_Comp_Glob_ms)); mean(abs(d_glob_r1));  mean(abs(d_glob_r2));  mean(abs(d_glob_all))],  2);

T_grupo = table(Grupo_Etiqueta, N_obs, Tau_Media_ms, Tau_DE_ms, Jitter_Media_ms, ...
    PAT_Bio_Med_ms, PAT_Bio_DE_ms, ...
    Err_Crudo_Med_ms, Err_Crudo_DE_ms, MAE_Crudo_ms, ...
    Err_CompInd_Med_ms, Err_CompInd_DE_ms, MAE_CompInd_ms, ...
    Err_CompGlob_Med_ms, Err_CompGlob_DE_ms, MAE_CompGlob_ms);

%% 6. Exportación de Resultados Tabulares y .MAT
if isfile(archivo_excel)
    delete(archivo_excel);
end
writetable(T_snr,   archivo_excel, 'Sheet', '01_Calidad_SNR');
writetable(T_lat,   archivo_excel, 'Sheet', '02_Latencia_Jitter');
writetable(T_pat,   archivo_excel, 'Sheet', '03_PAT_Concordancia');
writetable(T_grupo, archivo_excel, 'Sheet', '04_Resumen_Grupal');
writetable(T_swap,  archivo_excel, 'Sheet', '05_Comparativa_Swap');

writetable(T_full, archivo_csv_out);
save(archivo_mat_out, 'T_full', 'T_snr', 'T_lat', 'T_pat', 'T_grupo', 'T_swap', ...
     'datos_lat', 'tau_global_s', 'sigma_glob_s', 'ejemplo');

fprintf('\n========================================================================\n');
fprintf(' RESUMEN GRUPAL v2 (N = %d SUJETOS | 12 REGISTROS | %d LATIDOS TOTALES)\n', ...
        n_sujetos, length(pool_bio_all));
fprintf('========================================================================\n');
fprintf('tau_global (constante única) : %+.2f +/- %.2f ms\n', tau_global_s*1000, sigma_glob_s*1000);
fprintf('tau REG1 (N=6)               : %+.2f +/- %.2f ms (jitter medio = %.2f ms)\n', ...
        mean(T_r1.Tau_Latencia_ms), std(T_r1.Tau_Latencia_ms), mean(T_r1.Jitter_Sigma_ms));
fprintf('tau REG2 (N=6)               : %+.2f +/- %.2f ms (jitter medio = %.2f ms)\n', ...
        mean(T_r2.Tau_Latencia_ms), std(T_r2.Tau_Latencia_ms), mean(T_r2.Jitter_Sigma_ms));
fprintf('Delta Swap (REG1 - REG2)     : %+.2f +/- %.2f ms\n', ...
        mean(T_swap.Delta_Swap_R1_R2_ms), std(T_swap.Delta_Swap_R1_R2_ms));
fprintf('dPAT Pooled Crudo            : %+.2f +/- %.2f ms (MAE = %.2f ms)\n', ...
        mean(d_crudo_all), std(d_crudo_all), mean(abs(d_crudo_all)));
fprintf('dPAT Pooled Comp. Individual : %+.2f +/- %.2f ms (MAE = %.2f ms)\n', ...
        mean(d_ind_all), std(d_ind_all), mean(abs(d_ind_all)));
fprintf('dPAT Pooled Comp. Global     : %+.2f +/- %.2f ms (MAE = %.2f ms)\n', ...
        mean(d_glob_all), std(d_glob_all), mean(abs(d_glob_all)));
fprintf('\nArchivos guardados: %s, %s y %s\n', archivo_excel, archivo_csv_out, archivo_mat_out);

%% 7. Generación de Figuras de Alta Resolución (300 dpi) para Artículo IEEE
etiquetas_suj = erase(T_r1.ID_Sujeto, "P1_ACM_");

% --- FIGURA 1: Calidad de Señal (SNR) por Sujeto y Registro ---
fig1 = figure('Visible', 'off', 'Color', 'w', 'Position', [100 100 920 540]);
y_top_snr = ceil(max([T_full.SNR_PPG_Bio_dB; T_full.SNR_PPG_MAX_dB; 60]) / 10) * 10;

subplot(2,1,1);
hb1 = bar([T_r1.SNR_ECG_dB, T_r1.SNR_PPG_Bio_dB, T_r1.SNR_PPG_MAX_dB]);
hold on;
hl1 = yline(12, 'r--', 'LineWidth', 1.4);
set(gca, 'XTickLabel', etiquetas_suj, 'FontSize', 10);
ylabel('SNR (dB)'); grid on; ylim([0 y_top_snr]);
legend([hb1(1), hb1(2), hb1(3), hl1], ...
       {'ECG (Biopac SS2L)', 'PPG Biopac (SS4LA)', 'PPG MAX30102 (IR)', 'Umbral mínimo (12 dB)'}, ...
       'Location', 'northoutside', 'Orientation', 'horizontal', 'FontSize', 9.5);
title('Registro 1 (Posición original: SS4LA medio, MAX30102 índice)');

subplot(2,1,2);
bar([T_r2.SNR_ECG_dB, T_r2.SNR_PPG_Bio_dB, T_r2.SNR_PPG_MAX_dB]);
hold on;
yline(12, 'r--', 'LineWidth', 1.4);
set(gca, 'XTickLabel', etiquetas_suj, 'FontSize', 10);
ylabel('SNR (dB)'); xlabel('Voluntario'); grid on; ylim([0 y_top_snr]);
title('Registro 2 (Posición intercambiada: SS4LA índice, MAX30102 medio)');
guardar_figura(fig1, fullfile(carpeta_figuras, 'Fig1_Calidad_SNR_Grupo.png'));
close(fig1);

% --- FIGURA 2: Latencia (tau) y Jitter (sigma_tau) REG1 vs REG2 ---
fig2 = figure('Visible', 'off', 'Color', 'w', 'Position', [100 100 880 460]);
x_pos = 1:n_sujetos;
dx    = 0.16;
hold on; grid on;
h_r1 = errorbar(x_pos - dx, T_r1.Tau_Latencia_ms, T_r1.Jitter_Sigma_ms, 'bo-', ...
                'LineWidth', 1.3, 'MarkerFaceColor', 'b', 'CapSize', 7);
h_r2 = errorbar(x_pos + dx, T_r2.Tau_Latencia_ms, T_r2.Jitter_Sigma_ms, 'rs--', ...
                'LineWidth', 1.3, 'MarkerFaceColor', 'r', 'CapSize', 7);
h_gl = yline(tau_global_s * 1000, 'k-.', 'LineWidth', 1.4);
yline(0, 'k:', 'LineWidth', 0.9);
y_min_f2 = floor((min([T_r1.Tau_Latencia_ms - T_r1.Jitter_Sigma_ms; T_r2.Tau_Latencia_ms - T_r2.Jitter_Sigma_ms]) - 5) / 10) * 10;
y_max_f2 = max(0, ceil((max([T_r1.Tau_Latencia_ms + T_r1.Jitter_Sigma_ms; T_r2.Tau_Latencia_ms + T_r2.Jitter_Sigma_ms]) + 5) / 10) * 10);
ylim([y_min_f2 y_max_f2]);
set(gca, 'XTick', x_pos, 'XTickLabel', etiquetas_suj, 'FontSize', 10);
xlim([0.5 n_sujetos+0.5]);
xlabel('Voluntario'); ylabel('Latencia \tau \pm \sigma_\tau (ms)');
legend([h_r1, h_r2, h_gl], ...
       {'REG1 (Posición original)', 'REG2 (Dedos intercambiados)', ...
        sprintf('\\tau_{global} = %+.2f ms', tau_global_s*1000)}, ...
       'Location', 'northoutside', 'Orientation', 'horizontal', 'FontSize', 9.5);
title('Caracterización de Latencia Determinista y Jitter (MAX30102 vs. Biopac SS4LA)');
guardar_figura(fig2, fullfile(carpeta_figuras, 'Fig2_Latencia_Jitter_REG1_vs_REG2.png'));
close(fig2);

% --- FIGURA 3: Señales Alineadas y Puntos Fiduciales (Sujeto Representativo) ---
if isfield(ejemplo, 't_sync')
    t_z1 = 10; t_z2 = 16;   % Ventana limpia de 6 s para doble columna IEEE
    idx_zoom  = (ejemplo.t_sync >= t_z1) & (ejemplo.t_sync <= t_z2);
    ppg_bio_p = ejemplo.ppg_bio_filt / max(abs(ejemplo.ppg_bio_filt(idx_zoom)));
    ppg_max_p = ejemplo.ppg_max_filt / max(abs(ejemplo.ppg_max_filt(idx_zoom)));

    fig3 = figure('Visible', 'off', 'Color', 'w', 'Position', [100 100 880 600]);
    subplot(3,1,1);
    plot(ejemplo.t_sync, ejemplo.ecg_filt, 'k', 'LineWidth', 1.0); hold on;
    plot(ejemplo.t_R_validos, ejemplo.ecg_filt(ejemplo.idx_R_validos), 'ro', 'MarkerSize', 5, 'LineWidth', 1.2);
    xlim([t_z1 t_z2]); grid on; ylabel('ECG (mV)');
    title(sprintf('%s (%s) - ECG Derivación I y Picos R Detectados', ejemplo.ID_Sujeto, ejemplo.Registro), 'Interpreter', 'none');

    subplot(3,1,2);
    plot(ejemplo.t_sync, ppg_bio_p, 'b', 'LineWidth', 1.2); hold on;
    plot(ejemplo.t_sync, ppg_max_p, 'r--', 'LineWidth', 1.2);
    xlim([t_z1 t_z2]); ylim([-1.15 1.38]); grid on; ylabel('PPG Norm.');
    legend('Biopac SS4LA (Ref)', 'MAX30102 IR', 'Location', 'north', 'Orientation', 'horizontal', 'FontSize', 9);
    title('Ondas PPG Filtradas (Butterworth 4.º orden SOS, 0.5-15 Hz, Fase Cero)');

    subplot(3,1,3);
    plot(ejemplo.t_sync, ejemplo.dPPG_Biopac, 'b', 'LineWidth', 1.1); hold on;
    plot(ejemplo.t_sync, ejemplo.dPPG_MAX, 'r--', 'LineWidth', 1.1);
    plot(ejemplo.t_pie_bio_vec, interp1(ejemplo.t_sync, ejemplo.dPPG_Biopac, ejemplo.t_pie_bio_vec), 'bo', 'MarkerSize', 5, 'LineWidth', 1.2);
    plot(ejemplo.t_pie_max_vec, interp1(ejemplo.t_sync, ejemplo.dPPG_MAX,    ejemplo.t_pie_max_vec), 'rx', 'MarkerSize', 6, 'LineWidth', 1.4);
    xlim([t_z1 t_z2]); grid on; ylabel('dPPG/dt Norm.'); xlabel('Tiempo (s)');
    title(sprintf('Primera Derivada y Pie de Onda (\\tau = %+.2f ms, \\sigma_\\tau = %.2f ms)', ...
          ejemplo.tau_ind_s*1000, ejemplo.sigma_tau_s*1000));
    guardar_figura(fig3, fullfile(carpeta_figuras, 'Fig3_Senales_Fiduciales_Ejemplo.png'));
    close(fig3);

    % --- FIGURA 4: Evolución de PAT (Sujeto Ejemplo) + Error Residual Grupal ---
    d_ej = datos_lat{ejemplo.idx_res};
    fig4 = figure('Visible', 'off', 'Color', 'w', 'Position', [100 100 920 590]);

    subplot(2,1,1);
    plot(d_ej.t_R, d_ej.PAT_Bio * 1000,      'b-o',  'MarkerSize', 3.5, 'LineWidth', 1.1); hold on;
    plot(d_ej.t_R, d_ej.PAT_MAX_crudo * 1000,'r--s', 'MarkerSize', 3.5, 'LineWidth', 1.0);
    plot(d_ej.t_R, d_ej.PAT_MAX_ind * 1000,  'g-^',  'MarkerSize', 3.5, 'LineWidth', 1.2);
    plot(d_ej.t_R, d_ej.PAT_MAX_glob * 1000, 'm:',   'LineWidth', 1.4);
    xlim([0 ceil(max(d_ej.t_R))]); grid on;
    xlabel('Tiempo (s)'); ylabel('PAT (ms)');
    legend('PAT Biopac (Ref)', 'PAT MAX Crudo', 'PAT MAX Comp. (Ind.)', 'PAT MAX Comp. (Global)', ...
           'Location', 'northoutside', 'Orientation', 'horizontal', 'FontSize', 9);
    title(sprintf('%s (%s) - Evolución Latido a Latido del PAT', ejemplo.ID_Sujeto, ejemplo.Registro), 'Interpreter', 'none');

    subplot(2,1,2);
    et_12 = strcat(erase(T_full.ID_Sujeto, "P1_ACM_"), "-", erase(T_full.Registro, "EG"));
    x12   = 1:height(T_full);
    hold on; grid on;
    he1 = errorbar(x12 - 0.18, T_full.Error_Crudo_ms,     T_full.Error_Crudo_DE_ms,     'rs', 'MarkerFaceColor', 'r', 'CapSize', 4);
    he2 = errorbar(x12,        T_full.Error_Comp_Ind_ms,  T_full.Error_Comp_Ind_DE_ms,  'g^', 'MarkerFaceColor', 'g', 'CapSize', 4);
    he3 = errorbar(x12 + 0.18, T_full.Error_Comp_Glob_ms, T_full.Error_Comp_Glob_DE_ms, 'md', 'MarkerFaceColor', 'm', 'CapSize', 4);
    yline(0, 'k--', 'LineWidth', 1.1);
    set(gca, 'XTick', x12, 'XTickLabel', et_12, 'XTickLabelRotation', 30, 'FontSize', 9);
    xlim([0.4 height(T_full)+0.6]);
    ylabel('\DeltaPAT \pm DE (ms)'); xlabel('Sujeto - Registro');
    legend([he1, he2, he3], {'\DeltaPAT Crudo', '\DeltaPAT Comp. Individual', '\DeltaPAT Comp. Global'}, ...
           'Location', 'northoutside', 'Orientation', 'horizontal', 'FontSize', 9);
    title('Error Temporal Residual Pre- y Post-Compensación en los 12 Registros');
    guardar_figura(fig4, fullfile(carpeta_figuras, 'Fig4_Concordancia_PAT_Grupo.png'));
    close(fig4);
end

% --- FIGURA 5: Análisis de Concordancia Bland-Altman (Todos los Latidos Pooled) ---
fig5 = figure('Visible', 'off', 'Color', 'w', 'Position', [100 100 1000 420]);

media_crudo = (pool_bio_all + pool_crudo_all) * 500;
media_ind   = (pool_bio_all + pool_ind_all)   * 500;
media_glob  = (pool_bio_all + pool_glob_all)  * 500;

y_lim_ba = ceil(max(abs([d_crudo_all; d_ind_all; d_glob_all])) * 1.15 / 50) * 50;

subplot(1,3,1);
graficar_bland_altman(media_crudo, d_crudo_all, [0.85 0.20 0.20], 'A) Sin Compensar (Crudo)', y_lim_ba);

subplot(1,3,2);
graficar_bland_altman(media_ind,   d_ind_all,   [0.10 0.60 0.25], 'B) Compensado (Ind. por Registro)', y_lim_ba);

subplot(1,3,3);
graficar_bland_altman(media_glob,  d_glob_all,  [0.55 0.15 0.70], sprintf('C) Compensado (\\tau_{global} = %+.2f ms)', tau_global_s*1000), y_lim_ba);

guardar_figura(fig5, fullfile(carpeta_figuras, 'Fig5_BlandAltman_PAT_Pooled.png'));
close(fig5);

fprintf('Figuras actualizadas (300 dpi) en la carpeta "%s/".\n', carpeta_figuras);
fprintf('========================================================================\n');
fprintf(' PROCESAMIENTO v2 FINALIZADO CORRECTAMENTE.\n');
fprintf('========================================================================\n');

%% ==================== FUNCIONES AUXILIARES LOCALES ======================
function guardar_figura(fig_handle, ruta_salida)
    if ~isempty(which('exportgraphics'))
        exportgraphics(fig_handle, ruta_salida, 'Resolution', 300);
    else
        print(fig_handle, ruta_salida, '-dpng', '-r300');
    end
end

function graficar_bland_altman(promedios_ms, diferencias_ms, color_pts, titulo_txt, y_lim)
    sesgo = mean(diferencias_ms);
    de    = std(diferencias_ms);
    loa_p = sesgo + 1.96 * de;
    loa_n = sesgo - 1.96 * de;

    scatter(promedios_ms, diferencias_ms, 8, color_pts, 'filled', 'MarkerFaceAlpha', 0.35);
    hold on; grid on;
    yline(0,     'k:',  'LineWidth', 0.9);
    yline(sesgo, 'k-',  'LineWidth', 1.3);
    yline(loa_p, 'k--', 'LineWidth', 1.0);
    yline(loa_n, 'k--', 'LineWidth', 1.0);
    ylim([-y_lim, y_lim * 1.15]);
    xlabel('Media PAT (ms)'); ylabel('PAT_{MAX} - PAT_{Biopac} (ms)');
    title(titulo_txt, 'FontSize', 10);

    % Recuadro estadístico limpio sin colisión con la nube de puntos
    txt_box = sprintf('Sesgo: %+.2f ms\n+1.96 DE: %+.2f ms\n-1.96 DE: %+.2f ms', ...
                      sesgo, loa_p, loa_n);
    text(0.04, 0.96, txt_box, 'Units', 'normalized', ...
         'VerticalAlignment', 'top', 'HorizontalAlignment', 'left', ...
         'FontSize', 8.5, 'BackgroundColor', 'w', 'EdgeColor', [0.55 0.55 0.55], ...
         'Margin', 3);
end
