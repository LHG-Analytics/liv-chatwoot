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
end
