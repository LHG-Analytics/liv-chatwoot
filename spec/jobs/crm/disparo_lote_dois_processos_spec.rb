require 'rails_helper'

# LIV (5a): dois avisos do MESMO disparo e lote, com uma pessoa, dão UMA chamada à Meta. Cada execução é um
# PROCESSO (fork) com Redis e Postgres de verdade: o MockRedis dos outros specs não é visto entre processos.
# Sem transação de teste (o filho não a enxergaria); o que é criado é apagado no after.
# O Redis é o do REDIS_URL, com o mesmo padrão do Redis::Config (o do CI). Sem skip: sem Redis, o teste falha.
# rubocop:disable Style/GlobalVars, RSpec/SpecFilePathFormat
RSpec.describe Crm::DisparoLoteJob do
  self.use_transactional_tests = false

  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false,
                              message_templates: [{ 'name' => 'liv_oferta_dezembro', 'language' => 'es',
                                                    'components' => [{ 'type' => 'BODY', 'text' => '{{1}}, diciembre en Liv!' }] }])
  end
  let(:inbox) { channel.inbox }
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste', CAMPAIGN_SENDS_PER_MINUTE: '300', CRM_CAIXA_POR_MARCA: { liv: inbox.id }.to_json } }
  let(:prefixo) { "liv_dois_processos:#{SecureRandom.hex(8)}" }
  let(:filhos) { {} }

  around do |example|
    original = $alfred
    $alfred = novo_pool
    with_modified_env(env) { example.run }
  ensure
    $alfred = original
  end

  before do
    stub_lote
    stub_resultado
    simular_meta
  end

  after do
    filhos.each_key do |pid|
      Process.kill(:KILL, pid)
      Process.wait(pid)
    end
    limpar_banco
    Redis::Alfred.with { |c| c.keys('*').each { |registrada| c.del(registrada) } }
  end

  # Banco 15 e prefixo próprio. Cada processo cria o seu pool.
  def novo_pool
    espaco = prefixo # fixado antes do fork: pai e filhos usam o mesmo
    ConnectionPool.new(size: 2, timeout: 5) do
      url = ENV.fetch('REDIS_URL', 'redis://127.0.0.1:6379')
      redis = Redis.new(url: url, password: ENV.fetch('REDIS_PASSWORD', nil).presence, db: 15)
      Redis::Namespace.new(espaco, redis: redis)
    end
  end

  def limpar_banco
    banco = ActiveRecord::Base.connection
    ContactInbox.where(inbox_id: inbox.id).delete_all
    banco.tables.select { |t| banco.column_exists?(t, :account_id) }.each do |tabela|
      banco.delete("DELETE FROM #{banco.quote_table_name(tabela)} WHERE account_id = #{account.id.to_i}")
    end
    Account.where(id: account.id).delete_all
  end

  def limite = 20
  def meta_url = %r{graph\.facebook\.com/v13\.0/.+/messages}
  def chave(tipo) = format(described_class::CHAVE, disparo: '77', lote: 1, tipo: tipo)
  def aviso = described_class.perform_now('77', 1)

  def json(corpo) = { status: 200, body: corpo.to_json, headers: { 'Content-Type' => 'application/json' } }

  # Contagens no Redis de verdade: o a_request do WebMock não atravessa processos.
  def chamadas(nome) = Redis::Alfred.get("teste:#{nome}").to_i

  def stub_lote
    lote = { disparo_id: '77', lote: 1, de: 1, campanha: 'liv-diciembre', marca: 'liv', canal: 'whatsapp',
             whatsapp: { modelo: 'liv_oferta_dezembro', idioma: 'es', parametros_corpo: ['primeiro_nome'] },
             pessoas: [{ id_crm: 'aaaaaaaaaaaaaaaa', contato: '+593990000001', primeiro_nome: 'Ana' }] }
    stub_request(:get, 'https://crm.lhgmoteis.com.br/api/disparos/77/lote?n=1').to_return do
      Redis::Alfred.incr('teste:get')
      json(lote)
    end
  end

  def stub_resultado
    stub_request(:post, 'https://crm.lhgmoteis.com.br/api/disparos/77/lote/1/resultado').to_return do |request|
      Redis::Alfred.with { |c| c.rpush('teste:resultado', request.body) }
      json(ok: true)
    end
  end

  # O bloco roda dentro da chamada à Meta, depois de ela ser contada.
  def simular_meta(&durante)
    stub_request(:post, meta_url).to_return do
      numero = Redis::Alfred.incr('teste:meta')
      durante&.call(numero)
      json(messages: [{ id: "wamid.#{numero}" }])
    end
  end

  def resultados = Redis::Alfred.lrange('teste:resultado').map { |corpo| JSON.parse(corpo) }
  def resultado(enviados, falhas = []) = { 'enviados' => enviados, 'ids_executor' => enviados, 'falhas' => falhas }
  def interrompido = resultado(0, [{ 'id_crm' => 'aaaaaaaaaaaaaaaa', 'motivo' => 'rede: interrompido' }])

  # [chamadas à Meta, mensagens gravadas, corpos de resultado enviados ao CRM]
  def placar = [chamadas('meta'), Message.where(account_id: account.id, message_type: :template).count, resultados]

  # Processo filho: sai com exit! (sem at_exit do RSpec); a exceção dele volta como texto pelo pipe.
  def processo
    leitura, escrita = IO.pipe
    pid = fork do
      leitura.close
      $alfred = novo_pool
      yield
    rescue Exception => e # rubocop:disable Lint/RescueException
      escrita.write("#{e.class}: #{e.message}\n#{e.backtrace&.first(10)&.join("\n")}")
    ensure
      escrita.close
      exit!(true) # rubocop:disable Rails/Exit
    end
    escrita.close
    filhos[pid] = leitura
    pid
  end

  def esperar(pid)
    erro = Timeout.timeout(limite) { filhos.fetch(pid).read }
    status = Process.wait2(pid).last
    filhos.delete(pid).close
    raise "processo filho falhou: #{erro}" if erro.present?

    status
  end

  def outro_aviso = esperar(processo { aviso })

  # Dois processos esperam na mesma barreira (fim do pipe 'largada') e rodam juntos.
  def juntos
    prontos, avisar = IO.pipe
    largada, largar = IO.pipe
    pids = Array.new(2) do |indice|
      processo do
        largar.close
        avisar.write('.')
        largada.read
        yield indice
      end
    end
    Timeout.timeout(limite) { prontos.read(2) }
    largar.close
    pids.each { |pid| esperar(pid) }
  end

  # Segura o 1º processo dentro da chamada à Meta enquanto o bloco roda.
  def com_o_primeiro_na_meta
    dentro, avisar = IO.pipe
    espera, liberar = IO.pipe
    simular_meta do |numero|
      next unless numero == 1

      avisar.write('.')
      espera.wait_readable(limite)
    end
    primeiro = processo { aviso }
    avisar.close
    unless Timeout.timeout(limite) { dentro.read(1) }
      esperar(primeiro)
      raise 'o 1º processo terminou sem chamar a Meta'
    end
    yield
    liberar.write('.')
    esperar(primeiro)
  end

  def enfileirar_dois
    expect { 2.times { described_class.perform_later('77', 1) } }.to have_enqueued_job(described_class).with('77', 1).twice
    enqueued_jobs.select { |job| job['job_class'] == described_class.name }
  end

  it 'dois avisos ao mesmo tempo, em processos diferentes: uma mensagem só' do
    simular_meta { sleep 1 }

    juntos { aviso }

    expect(placar).to eq([1, 1, [resultado(1)]])
  end

  it 'o 1º está no meio do envio quando chega o 2º' do
    com_o_primeiro_na_meta do
      outro_aviso
      expect([chamadas('get'), chamadas('meta'), resultados]).to eq([1, 1, []])
    end

    expect(chamadas('get')).to eq(1)
    expect(placar).to eq([1, 1, [resultado(1)]])
  end

  # O 2º manda o resultado "a confirmar" com o envio em curso; o 1º perde a trava e não manda outro.
  it 'trava vencida no meio do envio: a marca da pessoa impede a 2ª mensagem' do
    com_o_primeiro_na_meta do
      Redis::Alfred.delete(chave(:lock))
      outro_aviso
    end

    expect(chamadas('get')).to eq(2)
    expect(placar).to eq([1, 1, [interrompido]])
  end

  it 'aviso preso na fila: os dois avisos rodam depois, em sequência' do
    enfileirar_dois

    perform_enqueued_jobs(only: described_class)

    expect(placar).to eq([1, 1, [resultado(1)]])
  end

  it 'aviso preso na fila: os dois avisos rodam depois, juntos em dois processos' do
    jobs = enfileirar_dois
    simular_meta { sleep 1 }

    juntos { |indice| ActiveJob::Base.execute(jobs[indice]) }

    expect(placar).to eq([1, 1, [resultado(1)]])
  end

  it 'o 1º processo morre (SIGKILL) depois de a Meta aceitar e antes de gravar' do
    simular_meta do |numero|
      next unless numero == 1

      Process.kill(:KILL, Process.pid)
      sleep
    end

    expect(esperar(processo { aviso }).termsig).to eq(Signal.list['KILL'])
    expect(Redis::Alfred.exists?(chave(:lock))).to be(true)

    Redis::Alfred.delete(chave(:lock)) # a trava órfã vence
    outro_aviso

    expect(placar).to eq([1, 0, [interrompido]])
  end

  # Contraprova, prova de que o teste detecta o defeito: sem o dono da trava e sem a marca em 'tentados'
  # (stubs, herdados pelos processos filhos), saem duas mensagens.
  it 'contraprova: sem a trava e sem a marca, os dois processos chamam a Meta' do
    # rubocop:disable RSpec/AnyInstance
    allow_any_instance_of(described_class).to receive(:marcar_tentado).and_return(true)
    allow_any_instance_of(described_class).to receive(:feito?).and_return(false)
    # rubocop:enable RSpec/AnyInstance
    # Contato já existente: o 2º não espera no índice único a transação aberta do 1º.
    contato = account.contacts.create!(name: 'Ana', phone_number: '+593990000001')
    inbox.contact_inboxes.create!(contact: contato, source_id: '593990000001')

    com_o_primeiro_na_meta do
      Redis::Alfred.delete(chave(:lock))
      outro_aviso
    end

    expect(placar).to eq([2, 2, [resultado(1)]])
  end
end
# rubocop:enable Style/GlobalVars, RSpec/SpecFilePathFormat
