require 'rails_helper'

RSpec.describe Crm::Eventos do
  describe '.saida?' do
    it 'aceita só a palavra de saída, sem importar acento, caixa ou pontuação' do
      expect(%w[SALIR salir ¡Salir! salir. STOP Baja].map { |t| described_class.saida?(t) }).to all(be(true))
    end

    it 'recusa frases que só contêm a palavra' do
      expect(['quiero salir', 'salir hoy?', 'cancelar', '', nil].map { |t| described_class.saida?(t) }).to all(be(false))
    end

    # Caso real (Chat LHG): o cliente respondeu a hora de saída da reserva ('Sair 12:00') e foi tirado das promoções.
    it 'recusa mensagem com qualquer número ou hora' do
      frases = ['Salir 12:00', 'salir 12h', 'salir a las 12', 'Salir 12', '12:00 salir', '2 - Salir', 'stop 2', 'Baja 1', "Salir\n12:00"]
      expect(frases.map { |t| described_class.saida?(t) }).to all(be(false))
    end

    it 'continua aceitando as saídas de hoje, com emoji ou espaços' do
      expect(['Salir', 'SALIR.', ' salir ', '¡Salir!', 'STOP', 'baja', 'salir 🙏'].map { |t| described_class.saida?(t) }).to all(be(true))
    end
  end

  describe '.codigo_falha' do
    it 'usa o código da Meta e, sem ele ou fora do formato do CRM, sem_retorno_meta' do
      expect([131_026, '131050', nil, '', 'a b'].map { |c| described_class.codigo_falha(c) })
        .to eq(%w[131026 131050 sem_retorno_meta sem_retorno_meta sem_retorno_meta])
    end
  end

  describe '.push' do
    it 'enfileira o flush só quando a fila completa um lote, não a cada evento acima de 500' do
      stub_const("#{described_class}::LOTE", 3)
      allow(Crm::EventosFlushJob).to receive(:perform_later)
      Redis::Alfred.delete(described_class::LISTS[:id_crm])

      with_modified_env(CRM_EVENTOS_TOKEN: 'token-de-teste') { 7.times { |i| described_class.push(:id_crm, { id: "e#{i}" }) } }

      expect(Crm::EventosFlushJob).to have_received(:perform_later).twice
    end
  end
end
