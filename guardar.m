function archivo = guardar(puerto, nombre, modo)
% Ejemplo: guardar("COM4", "P1_ACM_SUJ0Y_REGX", "S")
% P = piloto de 10 segundos. S = registro de 121 segundos.
% Compatible con el sketch que termina la captura enviando # FIN,numero

    puerto = string(puerto);
    nombre = string(nombre);
    modo = upper(string(modo));

    assert(any(modo == ["P","S"]), 'Usa P para piloto o S para 120 s.');
    assert(~isempty(regexp(char(nombre),'^[A-Za-z0-9_-]+$','once')), ...
        'Escribe el nombre sin extensión, espacios ni ruta.');

    carpeta = fileparts(mfilename('fullpath'));
    archivo = fullfile(carpeta, nombre + ".csv");

    if isfile(archivo)
        error('Ya existe %s. Usa otro nombre para conservar la toma.', archivo);
    end

    segundos = 10;
    if modo == "S"
        segundos = 121;
    end

    % Abrir el mismo puerto y usar la misma velocidad que el ESP32.
    fprintf('Abriendo %s a 250000 baudios...\n', puerto);
    placa = serialport(puerto, 250000, 'Timeout', 3);
    configureTerminator(placa, "LF");
    pause(2);   % Algunas placas se reinician al abrir el puerto.

    fprintf('Coloca el dedo y espera a que esté estable.\n');
    input('Presiona ENTER para iniciar la captura: ', 's');

    flush(placa, "input");
    writeline(placa, modo);  % MATLAB envía P o S al sketch.
    fprintf('Capturando %d segundos...\n', segundos);

    % Recibir por bloques para sostener las 400 muestras por segundo.
    buffer = zeros(1, (segundos + 5)*20000, 'uint8');
    usados = 0;
    reloj = tic;

    while true
        if toc(reloj) > segundos + 10
            if usados == 0
                error(['No llegó ningún dato. Comprueba el puerto y que ' ...
                       'la placa tenga cargado el sketch que acepta P y S.']);
            end
            error(['Llegaron datos, pero faltó el mensaje de cierre # FIN. ' ...
                   'Comprueba que cargaste la última versión del sketch.']);
        end

        disponibles = placa.NumBytesAvailable;
        if disponibles == 0
            pause(0.01);
            continue
        end

        anterior = usados;
        usados = usados + disponibles;
        assert(usados <= numel(buffer), 'Llegaron más datos de los previstos.');

        bloque = read(placa, disponibles, "uint8");
        buffer(anterior+1:usados) = bloque(:).';

        % Revisar también parte del bloque previo por si el mensaje se dividió.
        cola = char(buffer(max(1, anterior-160):usados));
        if ~isempty(regexp(cola, '# (FIN,\d+|ERROR:[^\r\n]*)\r?\n', 'once'))
            break
        end
    end

    clear placa   % Liberar el puerto serie.

    texto = erase(string(char(buffer(1:usados))), char(13));
    lineas = splitlines(strip(texto));

    fallo = lineas(startsWith(lineas, "# ERROR"));
    if ~isempty(fallo)
        error('El ESP32 canceló la toma: %s', fallo(1));
    end

    encabezado = "Tiempo_us,Trigger,PPG_IR_MAX30102,PPG_RED_MAX30102";
    inicio = find(lineas == encabezado);
    assert(isscalar(inicio), 'No se recibió el encabezado CSV esperado.');

    fin = regexp(char(lineas(end)), '^# FIN,(\d+)$', 'tokens', 'once');
    assert(~isempty(fin), 'La transmisión terminó sin confirmar el cierre.');

    filas = cellstr(lineas(inicio+1:end-1));
    n = numel(filas);
    assert(n > 1 && n == str2double(fin{1}), ...
        'La cantidad de filas recibidas difiere de la enviada por el ESP32.');

    formatoOK = regexp(filas, '^\d+,[01],\d+,\d+$', 'once');
    assert(all(~cellfun('isempty', formatoOK)), 'Se recibió una fila incompleta.');

    datos = sscanf(sprintf('%s\n', filas{:}), '%f,%f,%f,%f', [4 Inf]).';
    t = datos(:,1);
    trigger = datos(:,2);
    ir = datos(:,3);
    dt = diff(t);

    assert(t(1)==0 && all(dt>=1500 & dt<=3500), ...
        'Revisa las marcas de tiempo. Hay un intervalo inesperado.');
    assert(all(trigger(1:end-1)==1) && trigger(end)==0, ...
        'Falta la secuencia completa del trigger.');
    assert(t(end-1)<segundos*1e6 && t(end)>=segundos*1e6, ...
        'La duración recibida difiere de la seleccionada.');
    assert(all(datos(:,3:4)<=262143,'all'), ...
        'Se recibió una cuenta óptica fuera del rango de 18 bits.');

    tabla = array2table(datos, 'VariableNames', ...
        {'Tiempo_us','Trigger','PPG_IR_MAX30102','PPG_RED_MAX30102'});
    writetable(tabla, archivo);

    fprintf('\nCSV guardado en:\n%s\n', archivo);
    fprintf('Muestras con trigger alto: %d\n', n-1);
    fprintf('Frecuencia efectiva: %.2f Hz\n', (n-1)*1e6/t(end));
    fprintf('Mediana IR: %.0f cuentas (%.1f %% del rango)\n', ...
        median(ir(1:end-1)), 100*median(ir(1:end-1))/262143);

    % Mostrar cinco segundos centrales para ver la variación del pulso.
    ts = t/1e6;
    centro = segundos/2;
    ver = ts >= centro-2.5 & ts < centro+2.5;

    figure('Name','Piloto MAX30102');
    plot(ts(ver), ir(ver) - median(ir(ver)));
    grid on
    xlabel('Tiempo desde el trigger (s)');
    ylabel('Variación IR respecto a la mediana (cuentas)');
    title(nombre, 'Interpreter','none');
end