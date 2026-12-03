% PRIVATE VERIFICATION ONLY: do not include this test in the report.
addpath(fileparts(mfilename('fullpath')));
f = @(t,y) -y.*sin(y);
dfdy = @(t,y) -sin(y)-y.*cos(y);
a = 0; b = 3; alpha = 1; maxiter = 20; tol = 1e-12;
for N = [20,40]
    [t1,w1] = backeuler(f,dfdy,a,b,alpha,N,maxiter,tol);
    [t2,w2] = rk4(f,a,b,alpha,N);
    figure;
    plot(t1,w1,t2,w2);
    legend('Backward Euler','Runge-Kutta 4','Location','best');
    xlabel('t'); ylabel('w(t)'); title(sprintf('Private test, N = %d',N));
    grid on
end
