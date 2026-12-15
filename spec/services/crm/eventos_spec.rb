require 'rails_helper'

RSpec.describe Crm::Eventos do
  describe '.saida?' do
    it 'aceita só a palavra de saída, sem importar acento, caixa ou pontuação' do
      expect(%w[SALIR salir ¡Salir! salir. STOP Baja].map { |t| described_class.saida?(t) }).to all(be(true))
    end

    it 'recusa frases que só contêm a palavra' do
      expect(['quiero salir', 'salir hoy?', 'cancelar', '', nil].map { |t| described_class.saida?(t) }).to all(be(false))
    end
  end

  describe '.codigo_falha' do
    it 'usa o código da Meta e, sem ele ou fora do formato do CRM, sem_retorno_meta' do
      expect([131_026, '131050', nil, '', 'a b'].map { |c| described_class.codigo_falha(c) })
        .to eq(%w[131026 131050 sem_retorno_meta sem_retorno_meta sem_retorno_meta])
    end
  end
end
