require 'rails_helper'

# LIV: envio dos eventos ao CRM em lotes, com repetição só em 5xx/timeout.
RSpec.describe Crm::EventosFlushJob do
  let(:url) { 'https://crm.lhgmoteis.com.br/api/campanhas/eventos' }
  let(:key) { Crm::Eventos::LISTS[:id_crm] }
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste' } }

  def enfileirar(quantidade)
    quantidade.times { |i| Redis::Alfred.with { |c| c.rpush(key, { id: "wamid.#{i}:lido", tipo: 'lido' }.to_json) } }
  end

  around { |example| with_modified_env(env) { example.run } }

  before do
    [*Crm::Eventos::LISTS.values, described_class::LOCK_KEY].each { |k| Redis::Alfred.delete(k) }
    Crm::Eventos::LISTS.each_key do |tipo|
      Redis::Alfred.delete(format(described_class::FALHAS_KEY, tipo: tipo))
      Redis::Alfred.delete(format(described_class::PROXIMA_KEY, tipo: tipo))
    end
  end

  it '200: manda em lotes de até 500 com o token e tira da fila' do
    enfileirar(501)
    stub = stub_request(:post, url).with(headers: { 'Authorization' => 'Bearer token-de-teste' })
                                   .to_return(status: 200, body: { ok: true, gravados: 1 }.to_json, headers: { 'Content-Type' => 'application/json' })

    described_class.perform_now

    expect(stub).to have_been_requested.twice
    expect(Redis::Alfred.llen(key)).to eq(0)
  end

  it '200 com recusados: o log traz os motivos agrupados, sem dado de contato' do
    enfileirar(3)
    recusados = [{ i: 0, motivo: 'id_crm desconhecido nesta campanha' }, { i: 2, motivo: 'id_crm desconhecido nesta campanha' }]
    stub_request(:post, url).to_return(status: 200, body: { ok: true, gravados: 1, repetidos: 0, recusados: recusados }.to_json,
                                       headers: { 'Content-Type' => 'application/json' })
    allow(Rails.logger).to receive(:info)

    described_class.perform_now

    expect(Rails.logger).to have_received(:info)
      .with('CRM eventos id_crm: 3 enviados, 1 gravados, 0 repetidos, 2 recusados (2x id_crm desconhecido nesta campanha)')
  end

  it '5xx: mantém o lote e espera antes de tentar de novo' do
    enfileirar(3)
    stub = stub_request(:post, url).to_return(status: 503)

    described_class.perform_now
    described_class.perform_now

    expect(stub).to have_been_requested.once
    expect(Redis::Alfred.llen(key)).to eq(3)
  end

  it 'timeout conta como 5xx' do
    enfileirar(1)
    stub_request(:post, url).to_timeout

    described_class.perform_now
    expect(Redis::Alfred.llen(key)).to eq(1)
  end

  it '4xx: não repete; descarta o lote' do
    enfileirar(2)
    stub_request(:post, url).to_return(status: 422, body: { motivo: 'formato' }.to_json, headers: { 'Content-Type' => 'application/json' })

    described_class.perform_now
    expect(Redis::Alfred.llen(key)).to eq(0)
  end

  context 'without CRM_EVENTOS_TOKEN (desligado)' do
    let(:env) { { CRM_EVENTOS_TOKEN: nil } }

    it 'não chama o CRM' do
      enfileirar(1)
      described_class.perform_now
      expect(a_request(:post, url)).not_to have_been_made
    end
  end
end
