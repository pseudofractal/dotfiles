using {{camel}}
using Test

@testset "{{camel}}" begin
    @test greet() == "Hello from {{slug}}!"
end
