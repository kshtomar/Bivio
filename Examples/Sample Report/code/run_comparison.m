% Compare the trapezoid and Simpson rules on f(x) = exp(x) over [0, 1].
f = @(x) exp(x);
exact = exp(1) - 1;
ns = 2 .^ (1:8);
errT = zeros(size(ns));
errS = zeros(size(ns));
for k = 1:numel(ns)
    errT(k) = abs(trapezoid(f, 0, 1, ns(k)) - exact);
    errS(k) = abs(simpson(f, 0, 1, ns(k)) - exact);
end
loglog(ns, errT, 'o-', ns, errS, 's-');
xlabel('subintervals n'); ylabel('absolute error');
legend('trapezoid', 'Simpson', 'Location', 'southwest');
grid on;
exportgraphics(gcf, fullfile('figures', 'convergence.pdf'));
fprintf('%6d  %.3e  %.3e\n', [ns; errT; errS]);
